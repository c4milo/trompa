//! How a session of the simulated server runs a command, and when a transaction commits. Each rule is
//! from PostgreSQL's source, src/backend/tcop/postgres.c, unless it says otherwise.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");
const script_module = @import("script.zig");
const server_copy = @import("server_copy.zig");
const server_listen = @import("server_listen.zig");
const server_message = @import("server_message.zig");
const server_savepoint = @import("server_savepoint.zig");
const Name = @import("server_statements.zig").Name;
const Answer = script_module.Answer;
const Report = script_module.Report;
const Server = @import("server.zig").Server;

/// What one SQL text does: a command of a transaction, or an answer of the script by its place.
pub const Command = union(enum) {
    empty,
    begin: struct { is_read_only: bool },
    commit,
    rollback,
    savepoint: server_savepoint.Command,
    listen: Name,
    unlisten: Name,
    scripted: usize,

    /// The command of `sql`, or null when the script has no answer to it.
    pub fn of(script: []const Answer, sql: []const u8) ?Command {
        if (script_module.find(script, sql)) |index| return .{ .scripted = index };
        if (sql.len == 0) return .empty;
        if (std.mem.startsWith(u8, sql, "BEGIN")) return .{ .begin = .{ .is_read_only = std.mem.indexOf(u8, sql, " READ ONLY") != null } };
        if (std.mem.eql(u8, sql, "COMMIT")) return .commit;
        if (std.mem.eql(u8, sql, "ROLLBACK")) return .rollback;
        if (server_savepoint.command_of(sql)) |command| return .{ .savepoint = command };
        if (server_listen.name_behind(sql, "LISTEN ")) |channel| return .{ .listen = channel };
        if (server_listen.name_behind(sql, "UNLISTEN ")) |channel| return .{ .unlisten = channel };
        return null;
    }

    pub fn answer(self: *const Command, script: []const Answer) ?*const Answer {
        return switch (self.*) {
            .scripted => |index| &script[index],
            else => null,
        };
    }

    pub fn columns(self: *const Command, script: []const Answer) []const script_module.Column {
        const found = self.answer(script) orelse return &.{};
        return found.described_columns();
    }

    pub fn parameter_type_ids(self: *const Command, script: []const Answer) []const u32 {
        const found = self.answer(script) orelse return &.{};
        return found.parameter_type_ids;
    }

    pub fn failure_at(self: *const Command, script: []const Answer, stage: script_module.Stage) ?*const Report {
        const found = self.answer(script) orelse return null;
        return failure_of(found, stage);
    }

    /// Whether a transaction that failed takes the command (`IsTransactionExitStmt`).
    pub fn ends_failure(self: *const Command, script: []const Answer) bool {
        return switch (self.*) {
            .commit, .rollback => true,
            .savepoint => |*command| command.kind == .go_back,
            .scripted => |index| if (server_savepoint.command_of(script[index].sql)) |command| command.kind == .go_back else false,
            else => false,
        };
    }
};

/// Where a command is in the request that asked for it.
pub const Place = enum {
    /// An Execute. Its transaction commits at the Sync.
    extended,
    /// In a "Query", with other commands after it.
    middle,
    /// The last one of a "Query". Its transaction commits before the server says that it is complete.
    last,
};

/// What the server sends once a transaction has committed.
const Reply = struct { tag: ?[]const u8, is_ready: bool };

const Wait = struct {
    until_ns: u64,
    is_canceled: bool = false,
    is_timeout: bool = false,
    then: union(enum) {
        execute: struct { index: usize, place: Place },
        commit: Reply,
        /// A COPY has all its data.
        copy,
    },
};

/// What a session has done and not finished.
pub const Work = struct {
    transaction: enum { idle, implicit, block, failed } = .idle,
    /// Whether the BEGIN said "READ ONLY".
    is_read_only: bool = false,
    /// The kind of the message that runs. It says what follows an error.
    request: enum { extended, query, sync } = .extended,
    changes: server_savepoint.Changes = .{},
    sync_failure: ?*const Report = null,
    wait: ?Wait = null,
    /// The commands of a "Query" that have not run, and the bytes of its message.
    query: ?[]const u8 = null,
    query_bytes: usize = 0,

    /// A command outside a transaction starts one, which the end of the request commits.
    pub fn begin(self: *Work) void {
        if (self.transaction == .idle) self.transaction = .implicit;
    }

    /// Drops what has not committed.
    pub fn abort(self: *Work) void {
        const query_bytes = self.query_bytes;
        self.* = .{ .request = self.request, .query = self.query, .query_bytes = query_bytes };
    }

    pub fn status(self: *const Work) server_message.Status {
        return switch (self.transaction) {
            .idle, .implicit => .idle,
            .block => .in_transaction,
            .failed => .failed,
        };
    }
};

pub const failed_transaction: Report = .{
    .code = "25P02",
    .message = "current transaction is aborted, commands ignored until end of transaction block",
};
pub const user_cancel: Report = .{ .code = "57014", .message = "canceling statement due to user request" };
const timeout: Report = .{ .code = "57014", .message = "canceling statement due to statement timeout" };
/// The commit is local when this arrives (src/backend/replication/syncrep.c, `SyncRepWaitForLSN`).
const standby_cancel: Report = .{
    .severity = .warning,
    .code = "01000",
    .message = "canceling wait for synchronous replication due to user request",
    .detail = "The transaction has already committed locally, but might not have been replicated to the standby.",
};
const refused_write: Report = .{ .code = "25006", .message = "cannot execute INSERT in a read-only transaction" };
const already_in_transaction: Report = .{ .severity = .warning, .code = "25001", .message = "there is already a transaction in progress" };
const no_transaction: Report = .{ .severity = .warning, .code = "25P01", .message = "there is no transaction in progress" };

pub fn failure_of(answer: *const Answer, stage: script_module.Stage) ?*const Report {
    const failure = if (answer.failure) |*failure| failure else return null;
    return if (failure.stage == stage) &failure.report else null;
}

/// Starts a "Query", whose commands a semicolon ends. A script holds no semicolon in a command.
pub fn start_query(server: *Server, sql: []const u8) void {
    server.work.request = .query;
    server.work.query = std.mem.trimEnd(u8, sql, "; \n");
}

/// Runs the next command of a "Query".
pub fn next_piece(server: *Server, now_ns: u64) void {
    const rest = server.work.query.?;
    const end = std.mem.indexOfScalar(u8, rest, ';');
    const piece = std.mem.trim(u8, rest[0 .. end orelse rest.len], " \n");
    const command = Command.of(server.script, piece) orelse return server.fault("the script has no answer to the SQL");
    if (end) |at| server.work.query = rest[at + 1 ..] else end_query(server);
    server.work.begin();
    if (server.refuses_in_failed(&command)) return;
    if (command.failure_at(server.script, .parse)) |report| return fail(server, report);
    execute(server, command, if (end == null) .last else .middle, now_ns);
}

/// Drops the text of the "Query" once no command of it is left.
pub fn end_query(server: *Server) void {
    if (server.work.query == null) return;
    server.work.query = null;
    server.drop_input(server.work.query_bytes);
}

pub fn sync(server: *Server, now_ns: u64) void {
    server.work.request = .sync;
    if (server.work.transaction == .implicit) return commit(server, .{ .tag = null, .is_ready = true }, now_ns);
    if (server.work.sync_failure) |report| return fail(server, report);
    server.send_ready();
}

pub fn execute(server: *Server, command: Command, place: Place, now_ns: u64) void {
    server.work.begin();
    if (server.refuses_in_failed(&command)) return;
    switch (command) {
        .empty => {
            server.send(server_message.empty, .{'I'});
            if (place == .last) commit(server, .{ .tag = null, .is_ready = true }, now_ns);
        },
        .begin => |*options| {
            if (server.work.transaction == .block) {
                server.nested_begins += 1;
                server.send(server_message.report, .{&already_in_transaction});
            } else {
                server.savepoints.count = 0;
            }
            server.work.transaction = .block;
            server.work.is_read_only = options.is_read_only;
            complete(server, "BEGIN", place, now_ns);
        },
        .commit => end_transaction(server, true, place, now_ns),
        .rollback => end_transaction(server, false, place, now_ns),
        .savepoint => |*savepoint| server_savepoint.execute(server, savepoint, place, now_ns),
        .listen => |channel| {
            if (server.options.is_standby) return fail(server, &server_listen.standby_refusal);
            server.work.changes.channels.add_change(.{ .channel = channel, .is_listen = true });
            complete(server, "LISTEN", place, now_ns);
        },
        .unlisten => |channel| {
            server.work.changes.channels.add_change(.{ .channel = channel, .is_listen = false });
            complete(server, "UNLISTEN", place, now_ns);
        },
        .scripted => |index| start_scripted(server, index, place, now_ns),
    }
}

/// COMMIT and ROLLBACK end the transaction at once, and not at the Sync. A COMMIT of a transaction that
/// has failed rolls it back, and the server says so in the tag alone.
fn end_transaction(server: *Server, is_commit: bool, place: Place, now_ns: u64) void {
    const work = &server.work;
    if (work.transaction == .implicit) server.send(server_message.report, .{&no_transaction});
    if (is_commit and work.transaction != .failed) {
        return commit(server, .{ .tag = "COMMIT", .is_ready = place == .last }, now_ns);
    }
    work.abort();
    complete(server, "ROLLBACK", place, now_ns);
}

fn start_scripted(server: *Server, index: usize, place: Place, now_ns: u64) void {
    const delay_ns = server.script[index].delay_ns;
    if (delay_ns == 0) return finish_scripted(server, index, place, now_ns);
    const timeout_ns = server.statement_timeout_ns orelse std.math.maxInt(u64);
    server.work.wait = .{
        .until_ns = now_ns + @min(delay_ns, timeout_ns),
        .is_timeout = timeout_ns < delay_ns,
        .then = .{ .execute = .{ .index = index, .place = place } },
    };
}

/// A script can say that a command of a savepoint takes some time or fails, and the command still does what it does.
fn finish_scripted(server: *Server, index: usize, place: Place, now_ns: u64) void {
    const answer = &server.script[index];
    if (answer.warning) |*warning| server.send(server_message.report, .{warning});
    if (failure_of(answer, .execute)) |report| return fail(server, report);
    if (server_savepoint.command_of(answer.sql)) |*command| {
        if (failure_of(answer, .sync)) |report| server.work.sync_failure = report;
        return server_savepoint.execute(server, command, place, now_ns);
    }
    give_answer(server, index, place, now_ns);
}

fn give_answer(server: *Server, index: usize, place: Place, now_ns: u64) void {
    const answer = &server.script[index];
    if (answer.writes and (server.options.is_standby or server.work.is_read_only)) return fail(server, &refused_write);
    const columns = answer.described_columns();
    if (place != .extended and columns.len > 0) server.send(server_message.row_description, .{columns});
    switch (answer.copy) {
        .none => {},
        // A client of these tests refuses a COPY of a query, so the rest of the query never runs.
        .from_client => return server_copy.start(server, index, place),
        .to_client => server.send(server_message.copy_response, .{ 'H', answer.columns.len, answer.is_binary() }),
    }
    if (answer.gives_position) {
        var bytes: [@sizeOf(u64)]u8 = undefined;
        std.mem.writeInt(u64, &bytes, server.position(), .big);
        server.send(server_message.data_row, .{&[_]?[]const u8{&bytes}});
    }
    for (answer.rows) |row| {
        if (answer.copy == .none) server.send(server_message.data_row, .{row}) else server.send(server_message.copy_data, .{row[0].?});
    }
    if (failure_of(answer, .after_rows)) |report| return fail(server, report);
    if (answer.copy == .to_client) server.send(server_message.empty, .{'c'});
    note_changes(server, index, true);
    complete(server, answer.tag, place, now_ns);
}

/// Keeps what the statement does to the database and to its commit.
pub fn note_changes(server: *Server, index: usize, has_rows: bool) void {
    const answer = &server.script[index];
    server.work.changes.pending[index] += @intFromBool(answer.writes and has_rows);
    if (answer.notifies) |notice| server.work.changes.channels.add_notice(.{ .channel = notice.channel, .payload = notice.payload, .process_id = server.options.process_id });
    if (failure_of(answer, .commit)) |report| server.work.changes.commit_failure = report;
    if (failure_of(answer, .committed)) |report| server.work.changes.committed_failure = report;
    if (failure_of(answer, .sync)) |report| server.work.sync_failure = report;
    server.work.changes.standby_ns = @max(server.work.changes.standby_ns, answer.standby_ns);
}

pub fn complete(server: *Server, tag: []const u8, place: Place, now_ns: u64) void {
    if (place == .last and server.work.transaction == .implicit) {
        return commit(server, .{ .tag = tag, .is_ready = true }, now_ns);
    }
    server.send(server_message.command_complete, .{tag});
    if (place == .last) server.send_ready();
}

/// Commits, or rolls back when a check that waited for the commit fails. The change is in the database
/// before the wait for a standby.
fn commit(server: *Server, reply: Reply, now_ns: u64) void {
    const work = &server.work;
    if (work.changes.commit_failure) |report| {
        work.transaction = .idle;
        return fail(server, report);
    }
    server.database.commit(&work.changes.pending);
    server_listen.commit(server);
    if (work.changes.standby_ns == 0) return finish_commit(server, reply);
    work.wait = .{ .until_ns = now_ns + work.changes.standby_ns, .then = .{ .commit = reply } };
}

fn finish_commit(server: *Server, reply: Reply) void {
    const committed_failure = server.work.changes.committed_failure;
    server.work.abort();
    if (committed_failure) |report| return fail(server, report);
    if (reply.tag) |tag| server.send(server_message.command_complete, .{tag});
    if (reply.is_ready) server.send_ready();
}

/// Goes on after a wait that ended, or that a cancel ended.
pub fn end_wait(server: *Server, now_ns: u64) void {
    const wait = server.work.wait.?;
    server.work.wait = null;
    switch (wait.then) {
        .execute => |then| {
            if (wait.is_canceled) return fail(server, &user_cancel);
            if (wait.is_timeout) return fail(server, &timeout);
            finish_scripted(server, then.index, then.place, now_ns);
        },
        .commit => |reply| {
            if (wait.is_canceled) server.send(server_message.report, .{&standby_cancel});
            finish_commit(server, reply);
        },
        .copy => if (wait.is_canceled) fail(server, &user_cancel) else server_copy.complete(server, now_ns),
    }
}

/// Sends an error and drops what has not committed. After an error in the extended protocol, the server
/// drops each message until a Sync.
pub fn fail(server: *Server, report: *const Report) void {
    const work = &server.work;
    assert(report.severity != .warning);
    server.send(server_message.report, .{report});
    const is_in_block = work.transaction == .block or work.transaction == .failed;
    const is_read_only = work.is_read_only;
    end_query(server);
    work.abort();
    if (report.severity == .fatal) return server.end_session();
    if (is_in_block) {
        work.transaction = .failed;
        // The way back to a savepoint needs it.
        work.is_read_only = is_read_only;
    }
    switch (work.request) {
        .extended => server.is_skipping = true,
        .query, .sync => server.send_ready(),
    }
}
