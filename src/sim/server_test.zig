//! Tests of one session of the simulated server. `server_recording_test.zig` compares its messages with those of a real
//! server.
const std = @import("std");
const client_message = @import("client_message.zig");
const limits = @import("limits.zig");
const script_module = @import("script.zig");
const server_module = @import("server.zig");
const Answer = script_module.Answer;
const Database = script_module.Database;
const Server = server_module.Server;
const testing = std.testing;
const insert: Answer = .{ .sql = "INSERT", .tag = "INSERT 0 1", .writes = true };
const query_insert = "Q\x00\x00\x00\x0bINSERT\x00";
const startup_3_2 = "\x00\x00\x00\x10\x00\x03\x00\x02user\x00u\x00\x00";

const Session = struct {
    database: Database = .{},
    server: Server = undefined,
    output: [limits.stream_bytes_max]u8 = undefined,

    fn start(self: *Session, script: []const Answer) void {
        self.* = .{};
        self.server.init(script, &self.database, .{});
        self.server.receive(startup_3_2, 0);
        _ = self.server.take_output(&self.output);
    }

    /// The tags of the messages that the server sent.
    fn tags(self: *Session, buffer: []u8) ![]const u8 {
        var rest = self.server.take_output(&self.output);
        var count: usize = 0;
        while (count < buffer.len and rest.len > 0) : (count += 1) {
            buffer[count] = rest[0];
            rest = rest[(try client_message.whole_len(rest, 1)).?..];
        }
        return buffer[0..count];
    }
};

test "a session starts after the server refuses TLS" {
    var session: Session = .{};
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    session.server.init(&.{}, &session.database, .{ .process_id = 7 });
    session.server.receive("\x00\x00\x00\x08\x04\xd2\x16\x2f", 0);
    try testing.expectEqualStrings("N", session.server.take_output(&session.output));
    session.server.receive(startup_3_2, 0);
    try testing.expectEqualStrings("vRSSSKZ", try session.tags(&tags));
    try testing.expectEqual(null, session.server.violation);
}

test "a cancel names the session that it is for, and ends its connection" {
    var session: Session = .{};
    session.server.init(&.{}, &session.database, .{});
    session.server.receive("\x00\x00\x00\x10\x04\xd2\x16\x2e\x00\x00\x00\x07secr", 0);
    try testing.expectEqual(7, session.server.cancel_request);
    try testing.expectEqual(.ended, session.server.phase);
    try testing.expectEqual(0, session.server.output_len);
}

test "a client that breaks the protocol is a violation" {
    const Case = struct { bytes: []const u8, violation: []const u8 };
    const cases = [_]Case{
        .{ .bytes = "S\x00\x00\x00\x03", .violation = "a length is too short" },
        .{ .bytes = "S\x00\x00\x00\x05\x00", .violation = "a request is malformed" },
        .{ .bytes = "Q\x00\x00\x00\x07no\x00", .violation = "the script has no answer to the SQL" },
        .{ .bytes = "E\x00\x00\x00\x09\x00\x00\x00\x00\x00", .violation = "an Execute has no portal" },
    };
    var session: Session = undefined;
    for (&cases) |*case| {
        session.start(&.{insert});
        session.server.receive(case.bytes, 0);
        try testing.expectEqualStrings(case.violation, session.server.violation.?);
        try testing.expectEqual(.ended, session.server.phase);
    }
}

test "a statement whose client is gone still commits, and one that the server's end cuts does not" {
    var slow = insert;
    slow.delay_ns = 5;
    var session: Session = undefined;
    inline for (.{ true, false }) |is_client_gone| {
        session.start(&.{slow});
        session.server.receive(query_insert, 1);
        try testing.expectEqual(6, session.server.deadline());
        if (is_client_gone) session.server.end_of_input(2) else session.server.end_session();
        session.server.turn(5);
        try testing.expectEqual(0, session.database.committed[0]);
        session.server.turn(6);
        try testing.expectEqual(@intFromBool(is_client_gone), session.database.committed[0]);
        try testing.expectEqual(.ended, session.server.phase);
    }
}

test "the server can end a session after the commit, and before it says so" {
    var fatal = insert;
    fatal.failure = .{ .stage = .committed, .report = .{ .severity = .fatal, .code = "57P01", .message = "ended" } };
    var session: Session = undefined;
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    session.start(&.{fatal});
    session.server.receive(query_insert, 0);
    try testing.expectEqualStrings("E", try session.tags(&tags));
    try testing.expectEqual(1, session.database.committed[0]);
    try testing.expectEqual(.ended, session.server.phase);
}

test "an answer waits for a Flush or a Sync" {
    var session: Session = undefined;
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    for ([_][]const u8{ "H\x00\x00\x00\x04", "S\x00\x00\x00\x04" }, [_][]const u8{ "1", "1Z" }) |last, expected| {
        session.start(&.{insert});
        session.server.receive("P\x00\x00\x00\x0e\x00INSERT\x00\x00\x00", 0);
        try testing.expectEqualStrings("", try session.tags(&tags));
        session.server.receive(last, 0);
        try testing.expectEqualStrings(expected, try session.tags(&tags));
    }
}

test "a standby refuses a write, and says when it becomes a primary" {
    var session: Session = undefined;
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    session.start(&.{insert});
    session.server.options.is_standby = true;
    session.server.receive(query_insert, 0);
    try testing.expectEqualStrings("EZ", try session.tags(&tags));
    try testing.expectEqual(0, session.database.committed[0]);
    session.server.promote();
    session.server.receive(query_insert, 0);
    try testing.expectEqualStrings("CSZ", try session.tags(&tags));
    try testing.expectEqual(1, session.database.committed[0]);
    // It says so once.
    session.server.promote();
    session.server.receive(query_insert, 0);
    try testing.expectEqualStrings("CZ", try session.tags(&tags));
}

test "a transaction that only reads refuses a write, and the next one takes it" {
    var session: Session = undefined;
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    session.start(&.{insert});
    session.server.receive("Q\x00\x00\x00\x1cBEGIN READ ONLY; INSERT\x00Q\x00\x00\x00\x0dROLLBACK\x00", 0);
    try testing.expectEqualStrings("CEZCZ", try session.tags(&tags));
    session.server.receive(query_insert, 0);
    try testing.expectEqualStrings("CZ", try session.tags(&tags));
    try testing.expectEqual(1, session.database.committed[0]);
}

test "a server sees the log up to its place" {
    const where: Answer = .{ .sql = "WHERE", .columns = &.{.{ .name = "place", .type_id = 20 }}, .gives_position = true, .tag = "SELECT 1" };
    var applied: u64 = 2;
    var session: Session = undefined;
    session.start(&.{ insert, where });
    session.server.options.applied = &applied;
    for (0..3) |_| session.server.receive(query_insert, 0);
    try testing.expectEqual(4, session.database.position);
    try testing.expectEqual(4, session.database.committed_at[0]);
    try testing.expectEqual(4, session.server.position());
    session.server.options.is_standby = true;
    applied = 9;
    try testing.expectEqual(4, session.server.position());
    applied = 2;
    try testing.expectEqual(2, session.server.position());
    _ = session.server.take_output(&session.output);
    session.server.receive("Q\x00\x00\x00\x0aWHERE\x00", 0);
    const answer = session.server.take_output(&session.output);
    try testing.expect(std.mem.indexOf(u8, answer, "\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x02") != null);
}

test "a client of a slot confirms only what the server sent" {
    const sql = "START_REPLICATION SLOT \"s\" LOGICAL 0/0 (proto_version '1', binary 'true', publication_names '\"p\"')\x00";
    const query_start = "Q" ++ [_]u8{ 0, 0, 0, sql.len + @sizeOf(u32) } ++ sql;
    const status_start = "d\x00\x00\x00\x26r";
    for ([_]u8{ 5, 6 }) |last| {
        var session: Session = .{ .database = .{ .log = .{ .end = 5, .slot = .{ .name = "s", .confirmed = 5 }, .publication = "p" } } };
        session.server.init(&.{}, &session.database, .{});
        session.server.receive("\x00\x00\x00\x25\x00\x03\x00\x02user\x00u\x00replication\x00database\x00\x00", 0);
        session.server.receive(query_start, 0);
        try testing.expectEqual(.streaming, session.server.phase);
        const place = "\x00" ** 7 ++ [_]u8{last};
        session.server.receive(status_start ++ place ++ place ++ place ++ "\x00" ** @sizeOf(i64) ++ "\x00", 0);
        try testing.expectEqual(last > 5, session.server.violation != null);
    }
}
