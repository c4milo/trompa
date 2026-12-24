//! Writes the messages that a client sends (protocol.sgml, "Message Formats"). A call writes one whole
//! message, or it fails and writes nothing.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const Writer = core.Writer;
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const session = @import("session.zig");

/// The first byte of each message that a client sends once the session has started. The messages before
/// that have no tag.
pub const Tag = enum(u8) {
    bind = 'B',
    close = 'C',
    copy_data = 'd',
    copy_done = 'c',
    copy_fail = 'f',
    describe = 'D',
    execute = 'E',
    flush = 'H',
    parse = 'P',
    /// Each answer of a login has this byte. What the server asked for says which one it is.
    login_response = 'p',
    query = 'Q',
    sync = 'S',
    terminate = 'X',
};

/// A message that is not complete. Its length comes before its body, so `end` writes the length last.
pub const Open = struct {
    writer: *Writer,
    start: usize,
    length_index: usize,

    /// Starts a message with a tag, or one of those before the session, which have none.
    pub fn begin(writer: *Writer, tag: ?Tag) Writer.Error!Open {
        assert(writer.buffer.len <= limits.message_length_max);
        const start = writer.index;
        errdefer writer.index = start;
        if (tag) |known| try writer.int(u8, @intFromEnum(known));
        const length_index = writer.index;
        try writer.int(i32, 0);
        return .{ .writer = writer, .start = start, .length_index = length_index };
    }

    pub fn end(self: *const Open) void {
        assert(self.writer.index >= self.length_index + constants.length_bytes);
        const length = self.writer.index - self.length_index;
        self.writer.overwrite_int(i32, self.length_index, @intCast(length));
    }

    /// Takes the message back, as if it had never started.
    pub fn discard(self: *const Open) void {
        assert(self.start <= self.writer.index);
        self.writer.index = self.start;
    }
};

/// "SSLRequest": the server answers with one byte, `session.TlsReply`.
pub fn tls_request(writer: *Writer) Writer.Error!void {
    const message = try Open.begin(writer, null);
    errdefer message.discard();
    try writer.int(u32, constants.tls_request_code);
    message.end();
}

/// A setting that the session starts with. The server needs one named `user`.
pub const Setting = session.Setting;

/// "StartupMessage", with the settings of each list in turn. None has an empty name, because an empty name ends the message.
pub fn startup(writer: *Writer, version: u32, lists: []const []const Setting) Writer.StringError!void {
    const message = try Open.begin(writer, null);
    errdefer message.discard();
    try writer.int(u32, version);
    for (lists) |settings| {
        for (settings) |setting| {
            assert(setting.name.len > 0);
            try writer.string(setting.name);
            try writer.string(setting.value);
        }
    }
    try writer.string("");
    message.end();
}

/// "CancelRequest": the first and only message of a connection of its own.
pub fn cancel_request(writer: *Writer, key: *const session.CancelKey) Writer.Error!void {
    assert(key.secret.len >= limits.cancel_key_bytes_min and key.secret.len <= limits.cancel_key_bytes_max);
    const message = try Open.begin(writer, null);
    errdefer message.discard();
    try writer.int(u32, constants.cancel_request_code);
    try writer.int(u32, key.process_id);
    try writer.put(key.secret);
    message.end();
}

/// "SASLInitialResponse": the mechanism that the client chose, and its first message, whose parts follow each other.
pub fn sasl_initial_response(writer: *Writer, mechanism: []const u8, parts: []const []const u8) Writer.StringError!void {
    assert(mechanism.len > 0);
    const message = try Open.begin(writer, .login_response);
    errdefer message.discard();
    try writer.string(mechanism);
    var count: usize = 0;
    for (parts) |part| count += part.len;
    try writer.int(i32, @intCast(count));
    for (parts) |part| try writer.put(part);
    message.end();
}

/// "PasswordMessage": the password as it is.
pub fn password(writer: *Writer, text: []const u8) Writer.StringError!void {
    const message = try Open.begin(writer, .login_response);
    errdefer message.discard();
    try writer.string(text);
    message.end();
}

/// "SASLResponse": the next message of the mechanism.
pub fn sasl_response(writer: *Writer, data: []const u8) Writer.Error!void {
    const message = try Open.begin(writer, .login_response);
    errdefer message.discard();
    try writer.put(data);
    message.end();
}

/// "Query": one text with one statement or more, which the server runs in the simple protocol.
pub fn query(writer: *Writer, sql: []const u8) Writer.StringError!void {
    const message = try Open.begin(writer, .query);
    errdefer message.discard();
    try writer.string(sql);
    message.end();
}

/// "Parse": prepares `sql` under `name`. An empty name is the unnamed statement. The server chooses the
/// type of each parameter that `type_ids` does not reach.
pub fn parse(writer: *Writer, name: []const u8, sql: []const u8, type_ids: []const u32) Writer.StringError!void {
    assert(type_ids.len <= std.math.maxInt(u16));
    const message = try Open.begin(writer, .parse);
    errdefer message.discard();
    try writer.string(name);
    try writer.string(sql);
    try writer.int(u16, @intCast(type_ids.len));
    for (type_ids) |type_id| try writer.int(u32, type_id);
    message.end();
}

/// "Describe" of a prepared statement: asks for the types of its parameters and its columns.
pub fn describe_statement(writer: *Writer, name: []const u8) Writer.StringError!void {
    return name_statement(writer, .describe, name);
}

/// "Close" of a prepared statement. To close one that does not exist is no error.
pub fn close_statement(writer: *Writer, name: []const u8) Writer.StringError!void {
    return name_statement(writer, .close, name);
}

/// The byte that says that a name is a statement's and not a portal's ("Describe" and "Close").
const statement_kind: u8 = 'S';

fn name_statement(writer: *Writer, tag: Tag, name: []const u8) Writer.StringError!void {
    const message = try Open.begin(writer, tag);
    errdefer message.discard();
    try writer.int(u8, statement_kind);
    try writer.string(name);
    message.end();
}

/// "Execute" of the unnamed portal, for each of its rows.
pub fn execute(writer: *Writer) Writer.Error!void {
    try writer.put(&execute_message);
}

/// The two that end a request of one statement.
pub fn execute_and_sync(writer: *Writer) Writer.Error!void {
    try writer.put(&(execute_message ++ sync_message));
}

// Each statement that runs has these two, so they are made once.
const execute_message = made(execute_fields, constants.header_bytes + 1 + @sizeOf(i32));
const sync_message = made(sync_fields, constants.header_bytes);

fn made(comptime write: fn (*Writer) Writer.Error!void, comptime bytes: usize) [bytes]u8 {
    comptime {
        var message: [bytes]u8 = undefined;
        var writer: Writer = .init(&message);
        write(&writer) catch unreachable;
        assert(writer.index == bytes);
        return message;
    }
}

fn execute_fields(writer: *Writer) Writer.Error!void {
    const message = try Open.begin(writer, .execute);
    errdefer message.discard();
    try writer.int(u8, core.constants.string_end);
    try writer.int(i32, constants.execute_all_rows);
    message.end();
}

fn sync_fields(writer: *Writer) Writer.Error!void {
    const message = try Open.begin(writer, .sync);
    message.end();
}

/// "Sync": ends the requests that belong together. The server commits, and answers with
/// "ReadyForQuery".
pub fn sync(writer: *Writer) Writer.Error!void {
    try writer.put(&sync_message);
}

/// "Flush": asks for the answers to what came before. It ends no request.
pub fn flush(writer: *Writer) Writer.Error!void {
    const message = try Open.begin(writer, .flush);
    message.end();
}

/// "Terminate": the client ends the session.
pub fn terminate(writer: *Writer) Writer.Error!void {
    const message = try Open.begin(writer, .terminate);
    message.end();
}

/// "CopyData": a part of the data that a COPY asks for. A part needs no relation to the rows.
pub fn copy_data(writer: *Writer, data: []const u8) Writer.Error!void {
    const message = try Open.begin(writer, .copy_data);
    errdefer message.discard();
    try writer.put(data);
    message.end();
}

/// "CopyDone": the data ends here.
pub fn copy_done(writer: *Writer) Writer.Error!void {
    const message = try Open.begin(writer, .copy_done);
    message.end();
}

/// "CopyFail": refuses to send the data that a COPY asks for.
pub fn copy_fail(writer: *Writer, reason: []const u8) Writer.StringError!void {
    const message = try Open.begin(writer, .copy_fail);
    errdefer message.discard();
    try writer.string(reason);
    message.end();
}

// Tests. The bytes are written by hand from protocol.sgml.

const testing = std.testing;
const longest_bytes: usize = 256;

/// The bytes that `write` writes, checked with a buffer of exactly their length and with each shorter
/// one.
fn expect_written(expected: []const u8, write: anytype, arguments: anytype) !void {
    var buffer: [longest_bytes]u8 = undefined;
    for (0..expected.len) |size| {
        var short = Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, @call(.auto, write, .{&short} ++ arguments));
        try testing.expectEqual(@as(usize, 0), short.written().len);
    }
    var writer = Writer.init(buffer[0..expected.len]);
    try @call(.auto, write, .{&writer} ++ arguments);
    try testing.expectEqualSlices(u8, expected, writer.written());
}

test "the messages before the session have no tag" {
    try expect_written("\x00\x00\x00\x08\x04\xd2\x16\x2f", tls_request, .{});
    const lists = [_][]const Setting{ &.{.{ .name = "user", .value = "ada" }}, &.{}, &.{.{ .name = "database", .value = "" }} };
    try expect_written(
        "\x00\x00\x00\x1c\x00\x03\x00\x02user\x00ada\x00database\x00\x00\x00",
        startup,
        .{ constants.protocol_3_2, &lists },
    );
    const key: session.CancelKey = .{ .process_id = 7, .secret = "abcde" };
    try expect_written("\x00\x00\x00\x11\x04\xd2\x16\x2e\x00\x00\x00\x07abcde", cancel_request, .{&key});
}

test "the messages of a login" {
    try expect_written("p\x00\x00\x00\x0fSCRAM\x00\x00\x00\x00\x01n", sasl_initial_response, .{ "SCRAM", &[_][]const u8{"n"} });
    try expect_written("p\x00\x00\x00\x0cX\x00\x00\x00\x00\x02ab", sasl_initial_response, .{ "X", &[_][]const u8{ "a", "b" } });
    try expect_written("p\x00\x00\x00\x07ab\x00", password, .{"ab"});
    try expect_written("p\x00\x00\x00\x06c=", sasl_response, .{"c="});
}

test "the messages of a statement" {
    try expect_written("Q\x00\x00\x00\x0dSELECT 1\x00", query, .{"SELECT 1"});
    try expect_written(
        "P\x00\x00\x00\x14s1\x00SELECT\x00\x00\x01\x00\x00\x00\x14",
        parse,
        .{ "s1", "SELECT", &[_]u32{20} },
    );
    try expect_written("D\x00\x00\x00\x08Ss1\x00", describe_statement, .{"s1"});
    try expect_written("C\x00\x00\x00\x08Ss1\x00", close_statement, .{"s1"});
    try expect_written("E\x00\x00\x00\x09\x00\x00\x00\x00\x00", execute, .{});
    try expect_written("S\x00\x00\x00\x04", sync, .{});
    try expect_written("E\x00\x00\x00\x09\x00\x00\x00\x00\x00S\x00\x00\x00\x04", execute_and_sync, .{});
    try expect_written("X\x00\x00\x00\x04", terminate, .{});
}

test "the messages of a copy" {
    try expect_written("H\x00\x00\x00\x04", flush, .{});
    try expect_written("d\x00\x00\x00\x06\x00a", copy_data, .{"\x00a"});
    try expect_written("c\x00\x00\x00\x04", copy_done, .{});
    try expect_written("f\x00\x00\x00\x07no\x00", copy_fail, .{"no"});
}

test "a text with a zero byte is refused, and the message before it stays" {
    var buffer: [64]u8 = undefined;
    var writer = Writer.init(&buffer);
    try sync(&writer);
    const before = writer.written().len;
    try testing.expectError(error.ZeroByteInText, query(&writer, "SELECT 1\x00; DROP"));
    try testing.expectError(error.ZeroByteInText, parse(&writer, "s1", "SELECT\x00", &.{}));
    try testing.expectError(error.ZeroByteInText, password(&writer, "a\x00"));
    try testing.expectError(error.ZeroByteInText, startup(&writer, constants.protocol_3_0, &.{&.{.{ .name = "user", .value = "a\x00b" }}}));
    try testing.expectEqual(before, writer.written().len);
}
