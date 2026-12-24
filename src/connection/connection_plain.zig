//! The short way of most requests through a connection. A plain request (`progress_plain.zig`) goes out in one step when it is
//! one statement that the server has prepared, and the connection takes the messages that most answers are made of. All
//! others go through `connection_send.zig` and `connection_receive.zig`. So this holds no rule of its own, and it is here for
//! speed alone (docs/performance.md, "One query").
const std = @import("std");
const assert = std.debug.assert;
const wire = @import("wire");
const connection_end = @import("connection_end.zig");
const connection_receive = @import("connection_receive.zig");
const progress_plain = @import("progress_plain.zig");
const write_cursor = @import("write_cursor.zig");
const Connection = @import("connection.zig").Connection;
const Event = @import("connection.zig").Event;
const Request = @import("request.zig").Request;
const Progress = @import("progress.zig").Progress;
const Tag = wire.frame.Tag;
const TransactionStatus = wire.session.TransactionStatus;

/// The state of a request of one statement that the server has, before its answer.
const progress_at_start: Progress = .init(&.{ .kind = .statements, .part_count = 1 });

/// Writes a request that is one statement alone, which the server has prepared. No other request is there. False when it is
/// another one, or when the output has no space for it: nothing is written then.
pub fn submit(self: *Connection, request: *const Request) bool {
    assert(self.queue_count == 0 and self.written_count == 0);
    if (request.kind != .statements or request.is_in_transaction or request.parts.len != 1 or self.copy_refusal != .none) return false;
    const part = &request.parts[0];
    if (part.statement != .declared or !self.prepared.isSet(part.statement.declared)) return false;
    var writer = self.output.writer() orelse return false;
    write_cursor.write_alone(&writer, part) catch return false;
    self.queue[0] = .{
        .request = request,
        .progress = progress_at_start,
        .cursor = .at_end,
        .has_started = true,
        .end_at = self.output.place(&writer),
    };
    self.queue_count = 1;
    self.written_count = 1;
    self.is_spoiled = false;
    self.lacks_transaction = false;
    self.output.keep(&writer);
    return true;
}

/// Whether the oldest request is plain, so that `next` can read its answer.
pub fn is_plain(self: *const Connection) bool {
    if (self.phase != .ready or self.queue_count == 0 or self.long_row_left > 0) return false;
    return self.queue[0].progress.is_plain() and !connection_end.has_unwanted(self);
}

/// The next event of a plain request. Null says that the message at the start of the input is not whole, or that it is not a
/// usual one.
pub fn next(self: *Connection) ?*const Event {
    // The writer of a COPY is open for the oldest request alone, and that one is not plain.
    assert(self.copy_writer.internal.phase == .none);
    const progress = &self.queue[0].progress;
    const messages = self.input.messages();
    var rest = messages;
    // Each pass takes a message.
    for (0..messages.len) |_| {
        const len = wire.frame.whole_len(rest, self.input.body_bytes_max()) orelse break;
        if (!takes_quietly(progress, rest[0], rest[wire.constants.header_bytes..len])) {
            self.input.drop_messages(messages.len - rest.len);
            return give(self, rest, len);
        }
        rest = rest[len..];
    }
    self.input.drop_messages(messages.len - rest.len);
    return null;
}

/// Takes a message that gives the program nothing. False when it is another one.
inline fn takes_quietly(progress: *Progress, tag: u8, body: []const u8) bool {
    switch (tag) {
        @intFromEnum(Tag.bind_complete) => return body.len == 0 and progress_plain.on_bind_complete(progress),
        @intFromEnum(Tag.command_complete) => {
            const command = wire.command_tag.CommandTag.parse(body) catch return false;
            return connection_receive.command_of(command.text) == .other and progress_plain.on_complete(progress, command.rows);
        },
        else => return false,
    }
}

/// The event of the message at the start of the input, which has `len` bytes: rows, or the end of the request.
inline fn give(self: *Connection, input: []const u8, len: usize) ?*const Event {
    const progress = &self.queue[0].progress;
    switch (input[0]) {
        @intFromEnum(Tag.data_row) => {
            const rows_len = wire.row.whole_rows_len(input, self.input.body_bytes_max());
            if (rows_len == 0 or !progress_plain.takes_row(progress)) return null;
            return connection_receive.give_rows(self, input[0..rows_len]);
        },
        @intFromEnum(Tag.ready_for_query) => {
            const status = TransactionStatus.parse(input[wire.constants.header_bytes..len]) catch return null;
            const outcome = progress_plain.outcome_at_ready(progress, status) orelse return null;
            self.input.drop_messages(len);
            return connection_receive.end_request(self, &progress_plain.end_of(progress, outcome, status));
        },
        else => return null,
    }
}

// Tests.

const testing = std.testing;
const core = @import("core");
const value = @import("value");
const request_module = @import("request.zig");
const output_test_bytes: usize = 128;

const tested_statements = [_]value.Description{
    .{ .sql = "SELECT $1", .parameters = &.{}, .columns = &.{} },
    .{ .sql = "SELECT 2", .parameters = &.{}, .columns = &.{} },
};

/// A connection whose server has the first statement and not the second.
const Ready = struct {
    input: [output_test_bytes]u8 = undefined,
    output: [output_test_bytes]u8 = undefined,
    connection: Connection = undefined,

    fn start(self: *Ready, output_bytes: usize) void {
        self.connection = .init(&.{ .input = &self.input, .output = self.output[0..output_bytes], .statements = &tested_statements });
        self.connection.phase = .ready;
        self.connection.prepared.set(0);
        self.connection.is_spoiled = true;
        self.connection.lacks_transaction = true;
    }
};

const one_part = [_]request_module.Part{.{ .statement = .{ .declared = 0 }, .parameters = .{ .count = 1, .bytes = "\x00\x00\x00\x01a" } }};

test "a statement alone goes out by the short way as by the general one" {
    var short: Ready = .{};
    var general: Ready = .{};
    for ([_]*Ready{ &short, &general }) |ready| ready.start(output_test_bytes);
    const request: Request = .{ .kind = .statements, .parts = &one_part };
    try testing.expect(submit(&short.connection, &request));
    general.connection.submit_any(&request);
    const one = &short.connection;
    const other = &general.connection;
    try testing.expectEqualStrings(other.send_buffer(), one.send_buffer());
    try testing.expectEqual(other.queue[0], one.queue[0]);
    for ([_]*const Connection{ one, other }) |connection| {
        try testing.expect(connection.queue_count == 1 and connection.written_count == 1);
        try testing.expect(!connection.is_spoiled and !connection.lacks_transaction);
    }
}

test "a statement that will not go out ends before the connection reads" {
    var ready: Ready = .{};
    ready.start(output_test_bytes);
    const request: Request = .{ .kind = .statements, .is_in_transaction = true, .parts = &one_part };
    const connection = &ready.connection;
    connection.queue[0] = .{ .request = &request, .progress = .init(&.{ .kind = .statements, .is_in_transaction = true, .part_count = 1 }), .cursor = .at_end };
    connection.queue_count = 1;
    const answer = "2\x00\x00\x00\x04C\x00\x00\x00\x0dSELECT 0\x00Z\x00\x00\x00\x05T";
    @memcpy(ready.input[0..answer.len], answer);
    connection.input.end = answer.len;
    try testing.expectEqual(core.Cause.transaction_aborted, connection.next().?.ended.cause);
}

test "the short way refuses each other request, and writes nothing" {
    const plain: Request = .{ .kind = .statements, .parts = &one_part };
    var in_transaction = plain;
    in_transaction.is_in_transaction = true;
    var two_parts = plain;
    two_parts.parts = &(one_part ** 2);
    var unprepared = plain;
    unprepared.parts = &.{.{ .statement = .{ .declared = 1 } }};
    var dynamic = plain;
    dynamic.parts = &.{.{ .statement = .{ .dynamic = .{ .sql = "SELECT 1", .type_ids = &.{} } } }};
    const others = [_]Request{ in_transaction, two_parts, unprepared, dynamic, .{ .kind = .probe }, .{ .kind = .script, .script = "SELECT 1" } };
    for (&others) |*request| {
        var ready: Ready = .{};
        ready.start(output_test_bytes);
        try testing.expect(!submit(&ready.connection, request));
        try testing.expect(ready.connection.queue_count == 0 and ready.connection.is_sent() and ready.connection.is_spoiled);
    }
    // The server waits for the end of a COPY first.
    var refused: Ready = .{};
    refused.start(output_test_bytes);
    refused.connection.copy_refusal = .alone;
    try testing.expect(!submit(&refused.connection, &plain));
    var whole: Ready = .{};
    whole.start(output_test_bytes);
    try testing.expect(submit(&whole.connection, &plain));
    const needed = whole.connection.send_buffer().len;
    for (0..needed + 1) |output_bytes| {
        var ready: Ready = .{};
        ready.start(output_bytes);
        try testing.expectEqual(output_bytes == needed, submit(&ready.connection, &plain));
        try testing.expectEqual(output_bytes != needed, ready.connection.is_sent());
    }
}
