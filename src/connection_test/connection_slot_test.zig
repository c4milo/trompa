//! A connection makes a slot and holds its snapshot, against the simulated server (docs/design.md §4, "A first copy").
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const limits = @import("limits.zig");
const Connection = connection.Connection;
const Replication = connection.Replication;

const input_bytes: usize = 512;
const output_bytes: usize = connection.limits.replication_command_bytes_max;
/// The end of the log when the server makes the slot.
const log_end: u64 = 0x2a;

const Maker = struct {
    database: sim.Database,
    server: sim.Server = undefined,
    replication: Replication = undefined,
    connection: Connection = undefined,
    input: [input_bytes]u8 = undefined,
    output: [output_bytes]u8 = undefined,
    to_server: sim.Stream = .{},
    to_client: sim.Stream = .{},
    made_count: usize = 0,
    closed: ?connection.CloseCause = null,

    fn init(self: *Maker) !void {
        self.* = .{ .database = .{ .log = .{ .end = log_end, .publication = "items" } } };
        self.replication = .init(&.{ .slot = "copy", .publication = "items", .purpose = .new_slot });
        self.server.init(&.{}, &self.database, .{});
        self.connection = .init(&.{ .input = &self.input, .output = &self.output, .statements = &.{}, .replication = &self.replication });
        try self.connection.open(&.{ .security = .cleartext, .login = .trust, .user = "app", .replicates = true, .needed_settings = self.replication.needed_settings() });
    }

    /// Runs until neither side has more to say, or the session is over.
    fn run(self: *Maker) !void {
        for (0..limits.rounds_max) |_| {
            const has_moved = self.move();
            try self.take_events();
            if (self.closed) |cause| return self.replication.end_session(cause.of_request(true));
            if (!has_moved) return;
        }
        return error.Stuck;
    }

    fn move(self: *Maker) bool {
        const to_server = self.to_server.next(self.connection.send_buffer());
        if (to_server.len > 0) {
            self.server.receive(to_server, 0);
            self.connection.sent(to_server.len);
        }
        const free = self.connection.receive_buffer();
        const waiting = free[0..@min(self.server.flushed_len, free.len)];
        const to_client = self.server.take_output(free[0..self.to_client.next(waiting).len]);
        if (to_client.len > 0) self.connection.received(to_client.len);
        const is_server_gone = self.server.phase == .ended and self.server.flushed_len == 0;
        if (is_server_gone or self.to_server.is_at_end() or self.to_client.is_at_end()) self.connection.end_of_stream();
        return to_server.len > 0 or to_client.len > 0;
    }

    fn take_events(self: *Maker) !void {
        for (0..limits.rounds_max) |_| {
            const event = self.connection.next() orelse return;
            switch (event.*) {
                .started => {},
                .slot_made => |made| {
                    self.made_count += 1;
                    try testing.expectEqual(log_end, @intFromEnum(made.position));
                    try testing.expectEqualStrings(sim.snapshot_name, made.snapshot.view());
                },
                .closed => |closed| self.closed = closed.cause,
                else => return error.UnexpectedEvent,
            }
        }
        return error.Stuck;
    }

    /// The word of the client on the slot is true, whatever happened.
    fn check(self: *const Maker) !void {
        try testing.expectEqual(null, self.server.violation);
        const is_there = self.database.log.slot != null;
        switch (self.replication.slot_outcome) {
            .committed => try testing.expect(is_there and self.made_count == 1),
            .not_committed => try testing.expect(!is_there and self.made_count == 0),
            .unknown => try testing.expect(self.made_count == 0 and self.replication.refusal != null),
            .in_transaction => return error.UnexpectedOutcome,
        }
    }
};

test "a server makes a slot at the end of its log, and holds the snapshot" {
    var maker: Maker = undefined;
    try maker.init();
    try maker.run();
    try maker.check();
    try testing.expect(maker.made_count == 1 and maker.closed == null and maker.replication.refusal == null);
    const slot = &maker.database.log.slot.?;
    try testing.expectEqualStrings("copy", slot.name);
    try testing.expectEqual(log_end, slot.confirmed);
    // A word more would drop the snapshot. So the client says none, whatever it is asked for.
    maker.connection.send_status(true);
    try testing.expectEqual(0, maker.connection.send_buffer().len);
    maker.connection.close(.closed);
    try maker.run();
    try testing.expect(maker.server.has_terminate and maker.closed == .closed);
}

test "the end of a session at any byte leaves no doubt that the client does not name" {
    var whole: Maker = undefined;
    try whole.init();
    try whole.run();
    const sizes = [_]usize{ whole.to_server.delivered, whole.to_client.delivered };
    var maker: Maker = undefined;
    var unknown: usize = 0;
    for (sizes, 0..) |bytes, direction| for (0..bytes) |at| {
        errdefer std.debug.print("direction {d}, at the byte {d}\n", .{ direction, at });
        try maker.init();
        const stream = if (direction == 0) &maker.to_server else &maker.to_client;
        stream.cut_at = at;
        try maker.run();
        try maker.check();
        try testing.expectEqual(1, maker.made_count);
        try maker.init();
        stream.end_at = at;
        try maker.run();
        try maker.check();
        unknown += @intFromBool(maker.replication.slot_outcome == .unknown);
        // The client asks again only when no slot can be there.
        try testing.expectEqual(maker.replication.slot_outcome != .not_committed, maker.replication.refusal != null);
    };
    try testing.expect(unknown > 0);
}

test "a snapshot is gone with its session" {
    var maker: Maker = undefined;
    try maker.init();
    try maker.run();
    maker.server.end_session();
    try maker.run();
    try maker.check();
    try testing.expectEqual(core.Cause.connection, maker.replication.refusal.?.cause);
    try testing.expectEqual(.committed, maker.replication.slot_outcome);
}

test "an error says that no slot is there only when it comes before the server keeps the slot" {
    var maker: Maker = undefined;
    // The disk is full or fails, the server may not write the file, and an error with no code of its own.
    for ([_]*const [core.constants.sql_state_bytes]u8{ "53100", "58030", "42501", "XX000" }) |code| {
        try maker.init();
        maker.database.log.slot_file_error = code;
        try maker.run();
        try maker.check();
        try testing.expectEqual(core.Cause.server, maker.replication.refusal.?.cause);
        try testing.expect(maker.database.log.slot != null and maker.replication.slot_outcome == .unknown);
    }
    try maker.init();
    maker.database.log.slot = .{ .name = "other", .confirmed = 1 };
    try maker.run();
    try testing.expectEqual(core.Cause.server, maker.replication.refusal.?.cause);
    try testing.expectEqual(.not_committed, maker.replication.slot_outcome);
}

test "no slot is made on a server that could fill its disk, or without its publication" {
    var maker: Maker = undefined;
    for ([_]core.Cause{ .unlimited_log, .no_publication, .server }) |cause| {
        try maker.init();
        switch (cause) {
            .unlimited_log => maker.database.log.limit_megabytes = -1,
            .no_publication => maker.database.log.publication = null,
            else => maker.database.log.slot = .{ .name = "copy", .confirmed = 1 },
        }
        try maker.run();
        try testing.expectEqual(cause, maker.replication.refusal.?.cause);
        try testing.expect(maker.replication.slot_outcome == .not_committed and maker.made_count == 0);
        try testing.expectEqual(cause == .server, maker.database.log.slot != null);
    }
}
