//! How far the server has come with one request, and what that says about its transaction (docs/design.md
//! §6 and §7). It holds no bytes, so sapo can prove each step for each state and each message
//! (`spec/sapo/connection_proofs.zig`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const limits = @import("limits.zig");
const progress_copy = @import("progress_copy.zig");
const progress_describe = @import("progress_describe.zig");
const progress_transaction = @import("progress_transaction.zig");
const Cause = core.Cause;
const Kind = @import("request.zig").Kind;
const Outcome = core.Outcome;
const TransactionStatus = wire.session.TransactionStatus;

/// One bit for each statement of a batch.
pub const Parts = std.StaticBitSet(limits.batch_statements_max);

/// A message of the server, as far as the state of a request depends on it.
pub const Received = union(enum) {
    parse_complete,
    bind_complete,
    close_complete,
    /// The types of the parameters, and whether they are those that the program declares.
    parameters: bool,
    /// The same for the columns, or for the types that the statement names.
    columns: bool,
    row,
    /// A row that is longer than the connection keeps whole.
    long_row,
    complete: struct { command: Command, rows: u64 },
    empty_query,
    copy_in,
    copy_out,
    copy_data,
    /// Data of a COPY that is longer than the connection keeps whole.
    long_copy_data,
    copy_done,
    /// The server sent an ERROR, so the transaction ends without a commit.
    failure: enum { aborted_transaction, other },
    ready: TransactionStatus,
};

/// What a command did to the transaction, from the tag of its result. `rollback` says that it ended with no
/// commit.
pub const Command = enum { commit, rollback, other };

/// What the connection does next.
pub const Step = union(enum) {
    go_on,
    /// The row is for the program.
    row,
    /// The statement of this part is prepared, with the types that the program declares.
    prepared: u8,
    /// Each statement is prepared, so the request can run.
    run,
    /// The server waits for the data of a COPY, and gets none.
    refuse_copy,
    /// The server waits for the data of a COPY, and the program gives it.
    take_data,
    /// The data of a COPY is for the program.
    data,
    /// A statement of a bundle ran, and its transaction goes on.
    part_ended: PartEnd,
    ended: End,
};

pub const PartEnd = struct { part: u8, cause: ?Cause, rows: u64 };

pub const End = struct {
    /// Null when the request did what it was for.
    cause: ?Cause,
    outcome: Outcome,
    rows: u64,
    /// The statement that the cause is about.
    part: u8 = 0,
    /// False when the session is in a state that no other request can follow.
    is_session_usable: bool,
    /// Whether the server is in a transaction, which may have failed.
    is_transaction_open: bool = false,
    /// How many of BEGIN and of the savepoints before the first statement did not run. When there is one, the first of
    /// them is what failed.
    begins_left: u8 = 0,
};

/// What went to the socket before a connection ended.
pub const Sent = struct {
    /// The last byte of the request. Without its Sync or its whole query, the server commits nothing.
    is_whole: bool,
    /// The last byte of the commit of its transaction.
    is_commit_whole: bool = false,
};

/// The message that comes next, when nothing fails.
pub const Expects = enum {
    begin_parse,
    begin_bind,
    begin_complete,
    /// The three answers about the types that a statement names. They come before all else of the statement.
    names_parse,
    names_parameters,
    names_columns,
    close,
    parse,
    parameters,
    columns,
    copy_parse,
    bind,
    result,
    /// The end of the data that the program gives.
    client_data,
    /// The error that follows a refused COPY.
    copy_failure,
    ready,
};

pub const Error = error{Unexpected};
pub const Copy = progress_copy.Copy;

pub const Progress = struct {
    kind: Kind,
    is_in_transaction: bool,
    stage: enum { describing, running },
    expects: Expects,
    unusual: Unusual = .{},
    part: u8 = 0,
    part_count: u8,
    /// How many of BEGIN and of the savepoints before the first statement the server has not run, while `unusual.begins`.
    begins_left: u8 = 0,
    /// The first part whose types are not those that the program declares.
    mismatched_part: ?u8 = null,
    /// The parts whose statement the connection prepares before it runs any of them.
    unprepared: Parts,
    /// The parts whose SQL is known only at run time. They are described while they run.
    dynamic: Parts,
    /// The parts that name types whose ids only the database knows, while the server still has to describe them.
    named: Parts,
    are_names_right: bool = true,
    are_parameters_right: bool = true,
    copy: Copy = .none,
    /// The server has said what a command did.
    has_result: bool = false,
    cause: ?Cause = null,
    rows: u64 = 0,

    /// What is true of few requests. It is one byte, so that `is_plain` looks at all of it at once.
    pub const Unusual = packed struct(u8) {
        /// BEGIN or a savepoint comes before the first statement, and the server has not run it.
        begins: bool = false,
        /// Each part is a statement that has an end of its own.
        is_bundle: bool = false,
        /// The server sends the data of a COPY.
        is_copying: bool = false,
        /// The data of the request's own COPY has ended, or the server sends it.
        has_copied: bool = false,
        /// The program stopped its COPY before the server asked for the data.
        is_data_unwanted: bool = false,
        has_error: bool = false,
        has_commit: bool = false,
        has_rollback: bool = false,
    };

    pub const Options = struct {
        kind: Kind,
        is_in_transaction: bool = false,
        /// How many of BEGIN and of savepoints come before the first statement.
        begins: u8 = 0,
        is_bundle: bool = false,
        part_count: u8 = 0,
        unprepared: Parts = .initEmpty(),
        dynamic: Parts = .initEmpty(),
        named: Parts = .initEmpty(),
        copy: Copy = .none,
    };

    pub fn init(options: *const Options) Progress {
        assert(options.part_count <= limits.batch_statements_max and options.begins <= limits.begins_max);
        assert((options.kind == .statements) == (options.part_count > 0));
        assert(options.unprepared.intersectWith(options.dynamic).count() == 0);
        assert(options.copy == .load or options.named.subsetOf(options.unprepared));
        assert(options.copy == .none or options.part_count == 1);
        var self: Progress = .{
            .kind = options.kind,
            .is_in_transaction = options.is_in_transaction,
            .stage = if (options.unprepared.count() > 0) .describing else .running,
            .expects = .ready,
            .unusual = .{ .begins = options.begins > 0, .is_bundle = options.is_bundle },
            .part = @intCast(options.unprepared.findFirstSet() orelse 0),
            .part_count = options.part_count,
            .begins_left = options.begins,
            .unprepared = options.unprepared,
            .dynamic = options.dynamic,
            .named = options.named,
            .copy = options.copy,
        };
        self.expects = if (options.begins > 0) .begin_parse else self.first();
        assert(self.is_valid());
        return self;
    }

    /// What holds before and after each message. `spec/sapo/connection_proofs.zig` proves that no message
    /// breaks it, so it holds for a stream of any length.
    pub fn is_valid(self: *const Progress) bool {
        return self.is_plain() or self.is_valid_state();
    }

    /// Whether the request is statements that run, with no error, no BEGIN and no COPY. Most messages find a request like
    /// that, so `is_valid` asks this first. `spec/sapo/connection_proofs.zig` proves that each such state is valid.
    pub fn is_plain(self: *const Progress) bool {
        if (self.unusual != Unusual{} or self.kind != .statements or self.stage != .running or self.copy != .none) return false;
        if (self.unprepared.mask | self.dynamic.mask | self.named.mask != 0 or self.part_count > limits.batch_statements_max) return false;
        return switch (self.expects) {
            .bind, .result => self.part < self.part_count,
            .ready => self.part == self.part_count and self.part > 0,
            else => false,
        };
    }

    /// The same as `is_valid`, for each state.
    pub fn is_valid_state(self: *const Progress) bool {
        if (self.part > self.part_count or self.part_count > limits.batch_statements_max) return false;
        if ((self.kind == .statements) != (self.part_count > 0) or !self.are_flags_valid()) return false;
        if (self.unusual.is_bundle and (self.kind != .statements or !self.is_in_transaction)) return false;
        if (!progress_copy.is_valid(self)) return false;
        if (self.kind != .statements) return self.is_simple_valid();
        if (!self.are_parts_valid() or !self.is_begin_valid()) return false;
        return if (self.stage == .describing) progress_describe.is_valid(self) else self.is_running_valid();
    }

    fn are_flags_valid(self: *const Progress) bool {
        if (self.unusual.has_error and (self.expects != .ready or self.cause == null)) return false;
        if (self.unusual.is_copying and (self.expects != .result or (self.cause == null and self.copy == .none))) return false;
        if (self.has_result) return self.stage == .running;
        return !self.unusual.has_commit and !self.unusual.has_rollback;
    }

    /// The parts that a set holds are parts of the request, and no part is in both sets.
    fn are_parts_valid(self: *const Progress) bool {
        const all = (@as(u32, 1) << @intCast(self.part_count)) - 1;
        const unprepared: u32 = self.unprepared.mask;
        const dynamic: u32 = self.dynamic.mask;
        return (unprepared | dynamic | self.named.mask) & ~all == 0 and (unprepared | self.named.mask) & dynamic == 0;
    }

    /// The server answers BEGIN before all else, or an error comes first.
    inline fn is_begin_valid(self: *const Progress) bool {
        const waits = switch (self.expects) {
            .begin_parse, .begin_bind, .begin_complete => true,
            else => false,
        };
        if (!self.unusual.begins) return !waits;
        if (!self.is_in_transaction or self.begins_left == 0 or self.begins_left > limits.begins_max) return false;
        return waits or self.unusual.has_error;
    }

    fn is_running_valid(self: *const Progress) bool {
        if (self.unprepared.count() > 0 or (self.named.count() > 0 and self.copy != .load)) return false;
        const is_part = self.part < self.part_count;
        return switch (self.expects) {
            .begin_parse, .begin_bind, .begin_complete => self.part == 0,
            .parse, .parameters, .columns => is_part and (self.dynamic.isSet(self.part) or self.copy == .load),
            .names_parse, .names_parameters, .names_columns => is_part and self.named.isSet(self.part),
            .copy_parse, .client_data => is_part and self.copy != .none,
            .bind, .result, .copy_failure => is_part,
            .ready => self.unusual.has_error or !is_part,
            .close => false,
        };
    }

    fn is_simple_valid(self: *const Progress) bool {
        if (self.stage != .running or self.unusual.begins) return false;
        const is_end = self.kind.ends_transaction();
        if (self.is_in_transaction != is_end or (self.unusual.is_copying and self.kind != .script)) return false;
        if ((self.kind == .rollback or self.kind == .rollback_to) and self.unusual.has_commit) return false;
        return switch (self.expects) {
            // The way back to a savepoint has two results.
            .result => self.kind == .script or (is_end and (!self.has_result or (self.kind == .rollback_to and self.unusual.has_rollback))),
            .ready => self.unusual.has_error or self.kind == .probe or self.unusual.has_rollback or (self.kind == .commit and self.unusual.has_commit),
            .copy_failure => self.kind == .script,
            else => false,
        };
    }

    /// Takes the next message. An error says that the server broke the protocol, and the caller then
    /// closes the connection.
    pub fn receive(self: *Progress, message: Received) Error!Step {
        assert(self.is_valid());
        switch (message) {
            .close_complete => return self.follow(.close, .parse),
            .parse_complete => return switch (self.expects) {
                .begin_parse => self.follow(.begin_parse, .begin_bind),
                .copy_parse => self.follow(.copy_parse, .bind),
                .names_parse => self.follow(.names_parse, .names_parameters),
                else => self.follow(.parse, .parameters),
            },
            .bind_complete => return if (self.expects == .begin_bind) self.follow(.begin_bind, .begin_complete) else self.follow(.bind, .result),
            .parameters => |are_right| {
                if (self.expects == .names_parameters) {
                    self.are_names_right = are_right;
                    return self.follow(.names_parameters, .names_columns);
                }
                self.are_parameters_right = are_right;
                return self.follow(.parameters, .columns);
            },
            .columns => |are_right| return self.on_columns(are_right),
            .row, .long_row => return self.on_row(message == .row),
            .complete => |complete| return self.on_complete(complete.command, complete.rows),
            .empty_query => return self.on_complete(.other, 0),
            .copy_in, .copy_out => return self.on_copy(message == .copy_in),
            .copy_data, .long_copy_data => return progress_copy.on_data(self, message == .copy_data),
            .copy_done => {
                if (!self.unusual.is_copying) return error.Unexpected;
                self.unusual.is_copying = false;
                return .go_on;
            },
            .failure => |failure| return self.on_failure(if (failure == .aborted_transaction) .transaction_aborted else .server),
            .ready => |status| return self.on_ready(status),
        }
    }

    /// The end of a request whose connection ended first.
    pub fn end_at_loss(self: *const Progress, cause: Cause, sent: Sent) End {
        return .{
            .cause = self.cause orelse cause,
            .outcome = self.outcome_at_loss(sent),
            .rows = self.rows,
            .part = self.mismatched_part orelse self.part,
            .is_session_usable = false,
        };
    }

    fn follow(self: *Progress, expected: Expects, next: Expects) Error!Step {
        if (self.expects != expected) return error.Unexpected;
        self.expects = next;
        return .go_on;
    }

    /// What the stage expects first, once BEGIN is done.
    pub fn first(self: *const Progress) Expects {
        return switch (self.kind) {
            .statements => if (self.stage == .describing) progress_describe.start_of(self, self.part) else self.start_of_part(0),
            .script, .commit, .rollback, .rollback_to => .result,
            .probe => .ready,
        };
    }

    fn start_of_part(self: *const Progress, part: u8) Expects {
        if (part == self.part_count) return .ready;
        if (self.copy == .stream) return .copy_parse;
        if (self.copy == .load) return if (self.named.isSet(part)) .names_parse else .parse;
        return if (self.dynamic.isSet(part)) .parse else .bind;
    }

    fn on_columns(self: *Progress, are_right: bool) Error!Step {
        // A script describes the rows of each SELECT, and the program gets none of them.
        if (self.kind == .script and self.expects == .result and !self.unusual.is_copying) return .go_on;
        if (self.expects == .names_columns) return progress_describe.on_names(self, are_right);
        if (self.expects != .columns) return error.Unexpected;
        const are_all_right = are_right and self.are_parameters_right and self.are_names_right;
        if (self.copy == .load) return progress_copy.on_columns(self, are_all_right);
        if (self.stage == .running) return self.follow(.columns, .bind);
        return progress_describe.on_described(self, are_all_right);
    }

    fn on_row(self: *Progress, is_kept: bool) Error!Step {
        if (self.expects != .result or self.unusual.is_copying or self.copy != .none) return error.Unexpected;
        switch (self.kind) {
            .script => return .go_on,
            .statements => {},
            .commit, .rollback, .rollback_to, .probe => return error.Unexpected,
        }
        if (!is_kept and self.cause == null) self.cause = .row_too_large;
        return if (self.cause == null) .row else .go_on;
    }

    fn on_complete(self: *Progress, command: Command, rows: u64) Error!Step {
        if (self.expects == .begin_complete) {
            progress_transaction.on_begun(self);
            return .go_on;
        }
        if (self.expects != .result or self.unusual.is_copying or progress_copy.lacks_data(self)) return error.Unexpected;
        const is_first = !self.has_result;
        self.has_result = true;
        self.unusual.has_commit = self.unusual.has_commit or command == .commit;
        self.unusual.has_rollback = self.unusual.has_rollback or command == .rollback;
        self.rows +|= rows;
        switch (self.kind) {
            .statements => {
                self.part += 1;
                self.expects = self.start_of_part(self.part);
                if (self.unusual.is_bundle) return self.end_part();
            },
            .script => {},
            .commit, .rollback, .rollback_to => try progress_transaction.on_ended(self, command, is_first),
            .probe => unreachable,
        }
        return .go_on;
    }

    /// What a part came to does not touch the next one.
    fn end_part(self: *Progress) Step {
        const end: PartEnd = .{ .part = self.part - 1, .cause = self.cause, .rows = self.rows };
        self.cause = null;
        self.rows = 0;
        return .{ .part_ended = end };
    }

    fn on_copy(self: *Progress, is_from_client: bool) Error!Step {
        if (self.expects != .result or self.unusual.is_copying) return error.Unexpected;
        if (self.kind != .statements and self.kind != .script) return error.Unexpected;
        if (self.copy != .none) return progress_copy.start(self, is_from_client);
        if (is_from_client) {
            self.expects = .copy_failure;
            return .refuse_copy;
        }
        self.unusual.is_copying = true;
        if (self.cause == null) self.cause = .copy;
        return .go_on;
    }

    /// After an error the server drops what is left of the request, and then it is ready.
    fn on_failure(self: *Progress, cause: Cause) Step {
        // The first error is the one that ended the transaction. Wrong types can come before it, and they say more.
        if (!self.unusual.has_error and self.cause != .type_mismatch) self.cause = cause;
        self.unusual.has_error = true;
        self.unusual.is_copying = false;
        self.expects = .ready;
        return .go_on;
    }

    fn on_ready(self: *Progress, status: TransactionStatus) Error!Step {
        const is_script_done = self.kind == .script and self.expects == .result and self.has_result and !self.unusual.is_copying;
        if (self.expects != .ready and !is_script_done) return error.Unexpected;
        const is_usable = self.fits(status);
        if (self.stage == .describing and self.cause == null) {
            if (!is_usable) return error.Unexpected;
            self.stage = .running;
            self.named = .initEmpty();
            self.part = 0;
            self.expects = self.first();
            return .run;
        }
        const outcome = self.outcome_at_ready(is_usable);
        if (!is_usable and self.cause == null) self.cause = if (self.is_in_transaction) .protocol else .transaction_left_open;
        return .{ .ended = .{
            .cause = self.cause,
            .outcome = outcome,
            .rows = self.rows,
            .part = self.mismatched_part orelse self.part,
            .is_session_usable = is_usable,
            .is_transaction_open = status != .idle,
            .begins_left = if (self.unusual.begins) self.begins_left else 0,
        } };
    }

    /// Whether the transaction is in the state that the request leaves behind.
    fn fits(self: *const Progress, status: TransactionStatus) bool {
        if (!self.is_in_transaction or self.kind == .commit or self.kind == .rollback) return status == .idle;
        // An error of BEGIN itself leaves no transaction.
        return if (self.unusual.has_error) status != .in_transaction else status == .in_transaction;
    }

    fn outcome_at_ready(self: *const Progress, is_usable: bool) Outcome {
        if (self.kind == .commit) return if (self.unusual.has_commit) .committed else .not_committed;
        if (self.kind == .rollback or self.kind == .rollback_to or self.kind == .probe) return .not_committed;
        if (self.unusual.has_error or self.stage == .describing) return self.outcome_of_error();
        if (self.is_in_transaction) return if (is_usable) .in_transaction else .unknown;
        // A script can roll back a part of itself, and commit another part.
        if (self.unusual.has_rollback) return .unknown;
        return if (is_usable) .committed else self.outcome_of_error();
    }

    fn outcome_at_loss(self: *const Progress, sent: Sent) Outcome {
        const may_have_committed: Outcome = if (sent.is_whole) .unknown else .not_committed;
        switch (self.kind) {
            .rollback, .rollback_to, .probe => return .not_committed,
            .commit => {
                if (self.unusual.has_commit) return .committed;
                return if (self.expects == .ready) .not_committed else may_have_committed;
            },
            .statements, .script => {},
        }
        if (self.unusual.has_error or self.stage == .describing) return self.outcome_of_error();
        if (self.is_in_transaction) return if (sent.is_commit_whole) .unknown else .not_committed;
        return may_have_committed;
    }

    /// An error undoes all since the last commit. Only a script can have one inside.
    fn outcome_of_error(self: *const Progress) Outcome {
        return if (self.unusual.has_commit) .unknown else .not_committed;
    }
};
