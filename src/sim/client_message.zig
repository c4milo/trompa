//! Reads the messages that a client sends (docs/specs/protocol.sgml, "Message Formats"). `wire` writes
//! them, and this reader is apart from it, so that each one checks the other.
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const Reader = core.Reader;

pub const Error = Reader.Error;

/// A message before the session has started. It has no tag.
pub const Opening = union(enum) {
    tls_request,
    cancel_request: struct { process_id: u32, secret: []const u8 },
    startup: Startup,
};

pub const Startup = struct {
    version: u32,
    /// Pairs of a name and a value, each a string.
    settings: []const u8,

    /// The value of a setting, or null when the client did not send it.
    pub fn setting(self: *const Startup, name: []const u8) ?[]const u8 {
        var reader = Reader.init(self.settings);
        while (reader.rest().len > 0) {
            const found = reader.string() catch unreachable;
            const value = reader.string() catch unreachable;
            if (std.mem.eql(u8, found, name)) return value;
        }
        return null;
    }
};

pub const Request = union(enum) {
    query: []const u8,
    parse: Parse,
    bind: Bind,
    describe_statement: []const u8,
    close_statement: []const u8,
    execute,
    sync,
    flush,
    terminate,
    copy_data: []const u8,
    copy_done,
    copy_fail: []const u8,

    pub const Parse = struct { name: []const u8, sql: []const u8 };
    /// `values` holds each parameter, as its length and its bytes.
    pub const Bind = struct { statement: []const u8, value_count: u16, values: []const u8 };
};

/// The bytes of the message that `input` starts with, or null when more must arrive. `tag_bytes` is 0
/// for an opening and 1 for a request.
pub fn whole_len(input: []const u8, tag_bytes: usize) Error!?usize {
    if (input.len < tag_bytes + constants.length_bytes) return null;
    var reader = Reader.init(input[tag_bytes..]);
    const length = try reader.int(i32);
    if (length < constants.length_bytes) return error.Malformed;
    const len = tag_bytes + @as(usize, @intCast(length));
    return if (input.len < len) null else len;
}

pub fn parse_opening(message: []const u8) Error!Opening {
    var reader = Reader.init(message[constants.length_bytes..]);
    switch (try reader.int(u32)) {
        constants.tls_request => {
            try reader.finish();
            return .tls_request;
        },
        constants.cancel_request => {
            const process_id = try reader.int(u32);
            return .{ .cancel_request = .{ .process_id = process_id, .secret = reader.rest() } };
        },
        else => |version| return .{ .startup = .{ .version = version, .settings = try parse_settings(reader.rest()) } },
    }
}

/// Fails unless `bytes` holds pairs of strings and then an empty name. The result leaves that name out.
fn parse_settings(bytes: []const u8) Error![]const u8 {
    var reader = Reader.init(bytes);
    // Each pass takes a zero byte at least, so the bytes bound the loop.
    for (0..bytes.len + 1) |_| {
        const start = bytes.len - reader.left.len;
        const name = try reader.string();
        if (name.len == 0) {
            try reader.finish();
            return bytes[0..start];
        }
        _ = try reader.string();
    }
    unreachable;
}

pub fn parse_request(message: []const u8) Error!Request {
    var reader = Reader.init(message[constants.header_bytes..]);
    const request: Request = switch (message[0]) {
        'Q' => .{ .query = try reader.string() },
        'P' => .{ .parse = try parse_parse(&reader) },
        'B' => .{ .bind = try parse_bind(&reader) },
        'D' => .{ .describe_statement = try parse_statement_name(&reader) },
        'C' => .{ .close_statement = try parse_statement_name(&reader) },
        'E' => try parse_execute(&reader),
        'S' => .sync,
        'H' => .flush,
        'X' => .terminate,
        'd' => .{ .copy_data = try reader.take(reader.rest().len) },
        'c' => .copy_done,
        'f' => .{ .copy_fail = try reader.string() },
        else => return error.Malformed,
    };
    try reader.finish();
    return request;
}

/// The client's part of a login: the mechanism in the first message alone, and the message of SCRAM.
pub const Sasl = struct { mechanism: []const u8 = "", data: []const u8 };

pub fn parse_sasl(message: []const u8, is_first: bool) Error!Sasl {
    if (message[0] != 'p') return error.Malformed;
    var reader = Reader.init(message[constants.header_bytes..]);
    if (!is_first) return .{ .data = reader.rest() };
    const mechanism = try reader.string();
    const data = try reader.value() orelse return error.Malformed;
    try reader.finish();
    return .{ .mechanism = mechanism, .data = data };
}

/// A "PasswordMessage", with the password as it is.
pub fn parse_password(message: []const u8) Error![]const u8 {
    if (message[0] != 'p') return error.Malformed;
    var reader = Reader.init(message[constants.header_bytes..]);
    const password = try reader.string();
    try reader.finish();
    return password;
}

fn parse_parse(reader: *Reader) Error!Request.Parse {
    const name = try reader.string();
    const sql = try reader.string();
    _ = try reader.take(try reader.int(u16) * @sizeOf(u32));
    return .{ .name = name, .sql = sql };
}

/// A Bind of the unnamed portal, with each value in binary.
fn parse_bind(reader: *Reader) Error!Request.Bind {
    const portal = try reader.string();
    const statement = try reader.string();
    if (portal.len != 0) return error.Malformed;
    try parse_binary_format(reader);
    const value_count = try reader.int(u16);
    const from = reader.left;
    for (0..value_count) |_| _ = try reader.value();
    const values = from[0 .. from.len - reader.left.len];
    try parse_binary_format(reader);
    return .{ .statement = statement, .value_count = value_count, .values = values };
}

fn parse_binary_format(reader: *Reader) Error!void {
    if (try reader.int(u16) != 1) return error.Malformed;
    if (try reader.int(u16) != 1) return error.Malformed;
}

fn parse_statement_name(reader: *Reader) Error![]const u8 {
    if (try reader.int(u8) != constants.kind_statement) return error.Malformed;
    return reader.string();
}

/// An Execute of the unnamed portal, for each of its rows.
fn parse_execute(reader: *Reader) Error!Request {
    if ((try reader.string()).len != 0) return error.Malformed;
    if (try reader.int(i32) != 0) return error.Malformed;
    return .execute;
}

// Tests. `wire` writes each message, and this file reads it.

const testing = std.testing;
const wire = @import("wire");
const longest_bytes: usize = 256;

test "each opening of wire reads as itself" {
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try wire.client.tls_request(&writer);
    try testing.expectEqual(Opening.tls_request, try parse_opening(writer.written()));

    writer = core.Writer.init(&buffer);
    try wire.client.cancel_request(&writer, &.{ .process_id = 7, .secret = "secret" });
    const cancel = (try parse_opening(writer.written())).cancel_request;
    try testing.expectEqual(@as(u32, 7), cancel.process_id);
    try testing.expectEqualStrings("secret", cancel.secret);

    writer = core.Writer.init(&buffer);
    try wire.client.startup(&writer, wire.constants.protocol_3_2, &.{&.{ .{ .name = "user", .value = "ada" }, .{ .name = "empty", .value = "" } }});
    try testing.expectEqual(writer.written().len, (try whole_len(writer.written(), 0)).?);
    const startup = (try parse_opening(writer.written())).startup;
    try testing.expectEqualStrings("ada", startup.setting("user").?);
    try testing.expectEqualStrings("", startup.setting("empty").?);
    try testing.expectEqual(@as(?[]const u8, null), startup.setting("database"));
}

fn write_and_parse(buffer: []u8, write: anytype, arguments: anytype) !Request {
    var writer = core.Writer.init(buffer);
    try @call(.auto, write, .{&writer} ++ arguments);
    const message = writer.written();
    for (0..message.len) |end| try testing.expectEqual(@as(?usize, null), try whole_len(message[0..end], 1));
    try testing.expectEqual(message.len, (try whole_len(message, 1)).?);
    return parse_request(message);
}

test "each request of wire reads as itself" {
    var buffer: [longest_bytes]u8 = undefined;
    const parse = (try write_and_parse(&buffer, wire.client.parse, .{ "s1", "SELECT $1", &[_]u32{ 20, 25 } })).parse;
    try testing.expectEqualStrings("s1", parse.name);
    try testing.expectEqualStrings("SELECT $1", parse.sql);
    try testing.expectEqualStrings("s1", (try write_and_parse(&buffer, wire.client.describe_statement, .{"s1"})).describe_statement);
    try testing.expectEqualStrings("s1", (try write_and_parse(&buffer, wire.client.close_statement, .{"s1"})).close_statement);
    try testing.expectEqualStrings("SELECT 1", (try write_and_parse(&buffer, wire.client.query, .{"SELECT 1"})).query);
    try testing.expectEqualStrings("\x00a", (try write_and_parse(&buffer, wire.client.copy_data, .{"\x00a"})).copy_data);
    try testing.expectEqual(Request.copy_done, try write_and_parse(&buffer, wire.client.copy_done, .{}));
    try testing.expectEqual(Request.flush, try write_and_parse(&buffer, wire.client.flush, .{}));
    try testing.expectEqualStrings("no", (try write_and_parse(&buffer, wire.client.copy_fail, .{"no"})).copy_fail);
    try testing.expectEqual(Request.execute, try write_and_parse(&buffer, wire.client.execute, .{}));
    try testing.expectEqual(Request.sync, try write_and_parse(&buffer, wire.client.sync, .{}));
    try testing.expectEqual(Request.terminate, try write_and_parse(&buffer, wire.client.terminate, .{}));
}

test "a bind gives its values with their lengths" {
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    var bind = try wire.Bind.begin(&writer, "s1", 2);
    try bind.value("ab");
    try bind.null_value();
    try bind.end();
    const read = (try parse_request(writer.written())).bind;
    try testing.expectEqualStrings("s1", read.statement);
    try testing.expectEqual(@as(u16, 2), read.value_count);
    try testing.expectEqualStrings("\x00\x00\x00\x02ab\xff\xff\xff\xff", read.values);
}
