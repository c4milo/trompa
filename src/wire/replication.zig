//! What a server and a client say to each other while the server sends its changes (docs/specs/protocol.sgml,
//! "Streaming Replication Protocol"). Each of these is the body of a "CopyData" message. What a change is, is in
//! `change.zig`.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const client = @import("client.zig");
const Position = core.Position;

pub const Error = core.Reader.Error;

/// The first byte of each kind.
const Tag = enum(u8) {
    log_data = 'w',
    keepalive = 'k',
    standby_status = 'r',
};

/// "XLogData". The server's clock is in the message too, and nothing reads it.
pub const LogData = struct {
    /// Where the change is in the log. It is 0 for a message that is no change, such as the description of a table.
    start: Position,
    /// The bytes of the plugin that decodes the log.
    data: []const u8,
};

/// "Primary keepalive message": how far the server has come, when it has nothing to send.
pub const Keepalive = struct {
    /// The server has sent all that lies before this place.
    end: Position,
    /// The server closes the connection when it gets no answer.
    wants_reply: bool,
};

pub const FromServer = union(enum) {
    log_data: LogData,
    keepalive: Keepalive,

    pub fn parse(body: []const u8) Error!FromServer {
        var reader = core.Reader.init(body);
        const tag = try reader.int(u8);
        const first: Position = @enumFromInt(try reader.int(u64));
        if (tag == @intFromEnum(Tag.log_data)) {
            _ = try reader.take(end_bytes + clock_bytes);
            return .{ .log_data = .{ .start = first, .data = reader.rest() } };
        }
        if (tag != @intFromEnum(Tag.keepalive)) return error.Malformed;
        _ = try reader.take(clock_bytes);
        const wants_reply = try reader.int(u8);
        try reader.finish();
        if (wants_reply > 1) return error.Malformed;
        return .{ .keepalive = .{ .end = first, .wants_reply = wants_reply == 1 } };
    }
};

/// "Standby status update": the server can drop its log up to `stored`, and it never sends again what lies before. A
/// `stored` of 0 says nothing about that, and shows only that the client is there.
pub const Status = struct {
    stored: Position,
    /// Microseconds since 2000-01-01.
    clock_us: i64,
    wants_reply: bool,

    /// The whole message.
    pub const bytes: usize = 39;

    /// Writes the message, or fails and writes nothing.
    pub fn write(self: *const Status, writer: *core.Writer) core.Writer.Error!void {
        const message = try client.Open.begin(writer, .copy_data);
        errdefer message.discard();
        try writer.int(u8, @intFromEnum(Tag.standby_status));
        // The place that is written, the one that is flushed and the one that is applied.
        for (0..places) |_| try writer.int(u64, @intFromEnum(self.stored));
        try writer.int(i64, self.clock_us);
        try writer.int(u8, @intFromBool(self.wants_reply));
        message.end();
        assert(writer.index - message.start == bytes);
    }

    const places: usize = 3;
};

const end_bytes: usize = @sizeOf(u64);
const clock_bytes: usize = @sizeOf(i64);

// Tests.

const testing = std.testing;

fn at(place: u64) Position {
    return @enumFromInt(place);
}

test "the server sends a change with its place, or says how far it is" {
    const places = "\x00\x00\x00\x00\x01\x4f\x0a\x10" ++ "\x00\x00\x00\x00\x01\x4f\x0a\x48";
    const clock = "\x00\x02\xf3\x11\x22\x33\x44\x55";
    const change = try FromServer.parse("w" ++ places ++ clock ++ "B12");
    try testing.expectEqual(at(0x14f_0a10), change.log_data.start);
    try testing.expectEqualStrings("B12", change.log_data.data);
    const keepalive = try FromServer.parse("k" ++ places[8..] ++ clock ++ "\x01");
    try testing.expectEqual(Keepalive{ .end = at(0x14f_0a48), .wants_reply = true }, keepalive.keepalive);
    const quiet = try FromServer.parse("k" ++ places[8..] ++ clock ++ "\x00");
    try testing.expect(!quiet.keepalive.wants_reply);
}

test "a message that is too short, too long or of another kind is refused" {
    const place = "\x00\x00\x00\x00\x01\x4f\x0a\x10";
    for ([_][]const u8{ "", "w", "w" ++ place ++ place ++ place[1..], "k" ++ place ++ place, "k" ++ place ++ place ++ "\x02", "k" ++ place ++ place ++ "\x00\x00", "r" ++ place ++ place ++ "\x00" }) |body| {
        try testing.expectError(error.Malformed, FromServer.parse(body));
    }
}

test "the client says what it has stored" {
    var buffer: [Status.bytes]u8 = undefined;
    var writer: core.Writer = .init(&buffer);
    const status: Status = .{ .stored = at(0x14f_0a48), .clock_us = 0x0102_0304, .wants_reply = true };
    try status.write(&writer);
    const place = "\x00\x00\x00\x00\x01\x4f\x0a\x48";
    try testing.expectEqualStrings("d\x00\x00\x00\x26r" ++ place ** 3 ++ "\x00\x00\x00\x00\x01\x02\x03\x04" ++ "\x01", writer.written());
    var small: core.Writer = .init(buffer[1..]);
    try testing.expectError(error.NoSpaceLeft, status.write(&small));
    try testing.expectEqual(0, small.written().len);
}
