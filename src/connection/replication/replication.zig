//! One replication: what the program asked for, how far it is, and what the server may say next (docs/design.md §4,
//! "Logical replication"). It lives longer than its sessions, each of which is one connection.
//!
//! - `replication_command.zig` writes what a session asks for, and `replication_answer.zig` reads the answers.
//! - `replication_place.zig` holds the rules of the place in the log, and `replication_table.zig` those of a table.
//! - `replication_stream.zig` takes the changes.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const limits = @import("../limits.zig");
const stream = @import("replication_stream.zig");
const answer = @import("replication_answer.zig");
const command = @import("replication_command.zig");
const replication_place = @import("replication_place.zig");
const Change = @import("../change.zig").Change;
const Place = replication_place.Place;
const Position = core.Position;
const Setting = wire.client.Setting;
const TableLink = @import("replication_table.zig").TableLink;

pub const Options = struct {
    /// The names of the slot and of the publication. The caller has checked both.
    slot: []const u8,
    publication: []const u8,
    /// The last position that the program stored.
    after: ?Position = null,
    accepts_unlimited_log: bool = false,
    purpose: Purpose,
};

/// What the program wants from the server.
pub const Purpose = union(enum) {
    /// The changes of the tables that it lists, with one link for each of them.
    listed_tables: []TableLink,
    /// The changes of each table of the publication, with the values as texts.
    any_table,
    /// A slot and its snapshot, and no change.
    new_slot,
};

/// Why the replication cannot go on, on this connection or on another one.
pub const Refusal = struct {
    cause: core.Cause,
    /// The name of the table that the cause is about.
    table: ?[]const u8 = null,
};

/// What a message means to the connection.
pub const Step = enum { go_on, replicating, slot_made, change, refused };

pub const Error = wire.frame.Error;

/// `libpqrcv_connect` in libpqwalreceiver.c. Another server reads each text in the same way then.
const text_settings = [_]Setting{ .{ .name = "datestyle", .value = "ISO" }, .{ .name = "intervalstyle", .value = "postgres" }, .{ .name = "extra_float_digits", .value = "3" }, .{ .name = "bytea_output", .value = "hex" } };
/// A session that holds a snapshot says nothing, and it has a transaction: `SnapBuildExportSnapshot` in snapbuild.c. Before that
/// it waits for the lock of each older transaction: `SnapBuildWaitSnapshot`. `command.check` sets `transaction_timeout`.
const snapshot_settings = [_]Setting{ .{ .name = "idle_in_transaction_session_timeout", .value = "0" }, .{ .name = "idle_session_timeout", .value = "0" }, .{ .name = "lock_timeout", .value = "0" } };

pub const Replication = struct {
    slot: command.Name,
    publication: command.Name,
    accepts_unlimited_log: bool,
    purpose: Purpose,
    /// Whether the server has made the new slot. After an end in the middle, nobody knows.
    slot_outcome: core.Outcome = .not_committed,
    new_slot: ?answer.NewSlot = null,
    place: Place,
    /// The server of the last session.
    last: ?answer.Identity = null,
    refusal: ?Refusal = null,
    table_name: [limits.table_name_bytes_max]u8 = undefined,
    /// How much log the server keeps for a slot. Null when it sets no limit, or did not say.
    limit_bytes: ?u64 = null,
    /// How far the log of the server goes, as it last said.
    server_end: Position = replication_place.log_start,

    // The rest is of one session.
    stage: Stage = .identifying,
    /// What waits for space in the output.
    due: Due = .{},
    identity: ?answer.Identity = null,
    slot_state: ?answer.SlotState = null,
    /// How much of the last session's log is in this one.
    shared: ?Position = null,
    is_in_transaction: bool = false,
    /// Whether bytes of the server came since `take_received`.
    has_received: bool = false,
    /// The last change that came.
    change: Change = .{ .kind = .insert },

    pub const Stage = enum { identifying, checking, asking_history, starting, streaming, making_slot, holding_snapshot };

    const Due = struct {
        command: enum { none, identify, history, start, make_slot } = .none,
        status: enum { none, plain, asks_for_reply } = .none,
        /// Where the session starts.
        start: Position = replication_place.log_start,
    };

    pub fn init(options: *const Options) Replication {
        return .{
            .slot = .of(options.slot),
            .publication = .of(options.publication),
            .accepts_unlimited_log = options.accepts_unlimited_log,
            .purpose = options.purpose,
            .place = .init(options.after),
        };
    }

    /// What the session needs from the server, whatever the settings of the program and of the server are.
    pub fn needed_settings(self: *const Replication) []const Setting {
        return switch (self.purpose) {
            .listed_tables => &.{},
            .any_table => &text_settings,
            .new_slot => &snapshot_settings,
        };
    }

    /// The tables that the program lists.
    pub fn links(self: *const Replication) []TableLink {
        return if (self.purpose == .listed_tables) self.purpose.listed_tables else &.{};
    }

    /// A connection has started a session for this replication.
    pub fn begin(self: *Replication) void {
        assert(self.refusal == null and self.slot_outcome == .not_committed);
        for (self.links()) |*link| link.id = null;
        self.stage = .identifying;
        self.due = .{ .command = .identify };
        self.identity = null;
        self.slot_state = null;
        self.shared = null;
        self.is_in_transaction = false;
    }

    /// Ends the replication for a reason that no other session can change.
    pub fn refuse(self: *Replication, cause: core.Cause, table: ?[]const u8) Step {
        assert(self.refusal == null);
        self.refusal = .{ .cause = cause, .table = table };
        return .refused;
    }

    /// The session has ended. A slot that the server was about to make can be there, and a snapshot is gone with its session. So no
    /// other session goes on with either.
    pub fn end_session(self: *Replication, cause: core.Cause) void {
        if (self.refusal == null and self.slot_outcome != .not_committed) _ = self.refuse(cause, null);
    }

    /// Whether an error of the server ends the replication. The other errors can pass: the server is full, it stops, or the
    /// last session still has the slot.
    pub fn is_final(state: core.SqlState) bool {
        if (state == .object_in_use) return false;
        const class = state.class();
        for ([_]*const [class.len]u8{ "08", "53", "57", "58" }) |passing| if (std.mem.eql(u8, &class, passing)) return false;
        return true;
    }

    /// Whether an error in the answer to CREATE_REPLICATION_SLOT says that there is no new slot. `ReplicationSlotPersist` in slot.c
    /// keeps the slot in memory before it writes the file, so the slot stays when the disk fails. These errors come before that.
    pub fn undoes_new_slot(state: core.SqlState) bool {
        return switch (state) {
            .duplicate_object, .configuration_limit_exceeded, .object_not_in_prerequisite_state => true,
            .feature_not_supported, .syntax_error, .lock_not_available, .query_canceled => true,
            else => false,
        };
    }

    /// The log of the server goes this far, at least.
    pub fn see(self: *Replication, position: Position) void {
        if (position.includes(self.server_end)) self.server_end = position;
    }

    /// How many bytes of log the server keeps for the slot. A program that stored nothing yet has a slot that starts in the
    /// middle of the log.
    pub fn kept_bytes(self: *const Replication) u64 {
        if (self.purpose == .new_slot) return 0;
        return @intFromEnum(self.server_end) -| @intFromEnum(self.place.reported);
    }

    /// Takes a row that answers a command.
    pub fn take_row(self: *Replication, body: []const u8) Error!void {
        const row = try wire.row.Row.parse(body);
        switch (self.stage) {
            .identifying => self.identity = answer.Identity.parse(&row) orelse return error.Malformed,
            .checking => self.slot_state = answer.SlotState.parse(&row) orelse return error.Malformed,
            .asking_history => self.shared = answer.end_of_timeline(&row, self.last.?.timeline) orelse replication_place.log_start,
            .making_slot => self.new_slot = answer.NewSlot.parse(&row) orelse return error.Malformed,
            .starting, .streaming, .holding_snapshot => return error.Malformed,
        }
    }

    /// The server has answered a command, and waits for the next one.
    pub fn end_answer(self: *Replication) Error!Step {
        switch (self.stage) {
            .identifying => {
                const identity = self.identity orelse return error.Malformed;
                self.server_end = identity.end;
                self.stage = .checking;
                return .go_on;
            },
            .checking => return self.check(&(self.slot_state orelse return error.Malformed)),
            .asking_history => {
                if (self.shared == null) return error.Malformed;
                return self.start();
            },
            .making_slot => {
                if (self.new_slot == null) return error.Malformed;
                self.slot_outcome = .committed;
                self.stage = .holding_snapshot;
                return .slot_made;
            },
            // The server starts to send, or it gives an error. One that holds a snapshot has no command.
            .starting, .streaming, .holding_snapshot => return error.Malformed,
        }
    }

    /// Whether the server has what the replication needs.
    fn check(self: *Replication, state: *const answer.SlotState) Step {
        self.limit_bytes = state.limit_bytes;
        if (self.purpose == .new_slot) return self.check_new(state);
        const identity = &self.identity.?;
        if (self.last) |*last| {
            if (last.system != identity.system or state.confirmed == null) return self.refuse(.slot_lost, null);
        }
        if (state.is_lost) return self.refuse(.slot_lost, null);
        // The server says itself that it has no such slot.
        if (state.confirmed == null) return self.start();
        if (self.find_missing(state)) |cause| return self.refuse(cause, null);
        const last = self.last orelse return self.start();
        if (last.timeline == identity.timeline) return self.start();
        if (last.timeline < identity.timeline) {
            self.stage = .asking_history;
            self.due.command = .history;
            return .go_on;
        }
        // The server is older than the last one.
        self.shared = replication_place.log_start;
        return self.start();
    }

    /// What the server needs before a slot can keep its log.
    fn find_missing(self: *const Replication, state: *const answer.SlotState) ?core.Cause {
        if (state.limit_bytes == null and !self.accepts_unlimited_log) return .unlimited_log;
        return if (state.has_publication) null else .no_publication;
    }

    /// Whether the server can have a new slot. It says itself that it has one of this name.
    fn check_new(self: *Replication, state: *const answer.SlotState) Step {
        if (self.find_missing(state)) |cause| return self.refuse(cause, null);
        self.stage = .making_slot;
        self.due.command = .make_slot;
        return .go_on;
    }

    fn start(self: *Replication) Step {
        const identity = self.identity.?;
        const server: replication_place.Server = .{
            .slot = self.slot_state.?.confirmed orelse replication_place.log_start,
            .end = identity.end,
            .shared = self.shared orelse replication_place.log_end,
        };
        if (!self.place.can_start(&server)) return self.refuse(.slot_lost, null);
        self.last = identity;
        self.stage = .starting;
        self.due.start = self.place.start(&server);
        self.due.command = .start;
        return .go_on;
    }

    /// The server sends its changes from now on.
    pub fn begin_stream(self: *Replication) Error!Step {
        if (self.stage != .starting) return error.Malformed;
        self.stage = .streaming;
        return .replicating;
    }

    /// Notes what the program has stored, and tells the server. False for a position that the program cannot have from here.
    pub fn confirm(self: *Replication, position: Position) bool {
        if (!self.place.confirm(position)) return false;
        self.request_status(false);
        return true;
    }

    /// Tells the server how far the program is, as soon as the output is free.
    pub fn request_status(self: *Replication, asks_for_reply: bool) void {
        if (self.stage != .streaming) return;
        if (asks_for_reply) self.due.status = .asks_for_reply;
        if (self.due.status == .none) self.due.status = .plain;
    }

    /// Whether the server said something since the last call.
    pub fn take_received(self: *Replication) bool {
        defer self.has_received = false;
        return self.has_received;
    }

    pub fn has_due(self: *const Replication) bool {
        return self.due.command != .none or self.due.status != .none;
    }

    /// Writes what waits. It writes a message whole, or it fails and writes nothing of it.
    pub fn write_due(self: *Replication, writer: *core.Writer, clock_us: i64) core.Writer.Error!void {
        const start_index = writer.index;
        errdefer writer.index = start_index;
        switch (self.due.command) {
            .none => {},
            .identify => {
                try command.identify(writer);
                try command.check(writer, &self.slot, &self.publication);
            },
            .history => try command.history(writer, self.identity.?.timeline),
            .start => try command.start(writer, &self.slot, &self.publication, self.due.start, if (self.purpose == .any_table) .text else .binary),
            .make_slot => {
                try command.make_slot(writer, &self.slot);
                self.slot_outcome = .unknown;
            },
        }
        if (self.due.status != .none) {
            const status: wire.replication.Status = .{ .stored = self.place.say(), .clock_us = clock_us, .wants_reply = self.due.status == .asks_for_reply };
            try status.write(writer);
        }
        self.due = .{};
    }
};

const testing = std.testing;

test "an error that can pass does not end a replication" {
    // The server is full, it stops, its disk has a fault, and the last session still has the slot.
    for ([_]*const [5]u8{ "53300", "57P01", "58030", "08006", "55006" }) |code| try testing.expect(!Replication.is_final(core.SqlState.from_text(code).?));
    // No such slot, a slot that lost its log, and a user that has no right.
    for ([_]*const [5]u8{ "42704", "55000", "42501" }) |code| try testing.expect(Replication.is_final(core.SqlState.from_text(code).?));
}

test "a session tells no place before the server has started to send" {
    var replication: Replication = .init(&.{ .slot = "s", .publication = "p", .purpose = .any_table });
    replication.begin();
    const position: Position = @enumFromInt(9);
    replication.place.give(position);
    try testing.expect(replication.confirm(position));
    try testing.expectEqual(.none, replication.due.status);
    replication.stage = .streaming;
    try testing.expect(replication.confirm(position));
    try testing.expectEqual(.plain, replication.due.status);
}
