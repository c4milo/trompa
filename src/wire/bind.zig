//! Writes a "Bind" message (protocol.sgml): the parameters of a prepared statement. It binds them to the
//! unnamed portal, with each parameter and each result in binary.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const Writer = core.Writer;
const client = @import("client.zig");
const constants = @import("constants.zig");
const Format = @import("description.zig").Format;
const row = @import("row.zig");

/// A Bind that waits for its parameters. After a write that fails, the caller calls `discard`.
pub const Bind = struct {
    message: client.Open,
    parameters_left: u16,

    pub fn begin(writer: *Writer, statement: []const u8, parameter_count: u16) Writer.StringError!Bind {
        const message = try client.Open.begin(writer, .bind);
        errdefer message.discard();
        try writer.string("");
        try writer.string(statement);
        try one_format(writer);
        try writer.int(u16, parameter_count);
        return .{ .message = message, .parameters_left = parameter_count };
    }

    /// The next parameter, as the bytes of its binary form.
    pub fn value(self: *Bind, bytes: []const u8) Writer.Error!void {
        assert(self.parameters_left > 0);
        try self.message.writer.value(bytes);
        self.parameters_left -= 1;
    }

    /// The next parameter is NULL.
    pub fn null_value(self: *Bind) Writer.Error!void {
        assert(self.parameters_left > 0);
        try self.message.writer.null_value();
        self.parameters_left -= 1;
    }

    /// Ends the message. The caller has given each parameter.
    pub fn end(self: *const Bind) Writer.Error!void {
        assert(self.parameters_left == 0);
        try one_format(self.message.writer);
        self.message.end();
    }

    pub fn discard(self: *const Bind) void {
        self.message.discard();
    }
};

/// Writes a whole Bind, whose parameters are in their form on the wire: `bytes` holds `count` of them, each with its
/// length before it. Each statement that runs goes through here, so it asks for its space once.
pub fn bind_encoded(writer: *Writer, statement: []const u8, bytes: []const u8, count: u16) Writer.StringError!void {
    assert(row.values_are_whole(bytes, count));
    if (core.reader.string_len(statement) != null) return error.ZeroByteInText;
    // The name of the portal is empty, so its zero byte is all there is of it.
    const names_bytes = 1 + statement.len + 1;
    const length = constants.length_bytes + names_bytes + binary_format.len + @sizeOf(u16) + bytes.len + binary_format.len;
    const message = try writer.reserve(constants.tag_bytes + length);
    message[0] = @intFromEnum(client.Tag.bind);
    std.mem.writeInt(i32, message[constants.tag_bytes..constants.header_bytes], @intCast(length), .big);
    message[constants.header_bytes] = core.constants.string_end;
    const name = message[constants.header_bytes + 1 ..];
    @memcpy(name[0..statement.len], statement);
    name[statement.len] = core.constants.string_end;
    const values = name[statement.len + 1 ..];
    values[0..binary_format.len].* = binary_format;
    std.mem.writeInt(u16, values[binary_format.len..][0..@sizeOf(u16)], count, .big);
    const after_count = values[binary_format.len + @sizeOf(u16) ..];
    @memcpy(after_count[0..bytes.len], bytes);
    after_count[bytes.len..][0..binary_format.len].* = binary_format;
}

/// A list of one format, `Format.binary`, which then applies to each value.
const binary_format = [_]u8{ 0, 1, 0, 1 };

/// A list of one format, which then applies to each value.
fn one_format(writer: *Writer) Writer.Error!void {
    try writer.int(u16, 1);
    try writer.int(u16, @intFromEnum(Format.binary));
}

// Tests.

const testing = std.testing;

const parameters = [_]?[]const u8{ "ab", null, "" };

fn write_bind(writer: *Writer) Writer.StringError!void {
    var bind = try Bind.begin(writer, "s1", parameters.len);
    errdefer bind.discard();
    for (parameters) |parameter| {
        if (parameter) |bytes| try bind.value(bytes) else try bind.null_value();
    }
    try bind.end();
}

const written_bind = "B\x00\x00\x00\x20\x00s1\x00\x00\x01\x00\x01\x00\x03" ++
    "\x00\x00\x00\x02ab\xff\xff\xff\xff\x00\x00\x00\x00\x00\x01\x00\x01";

test "a bind holds each parameter, with NULL apart from an empty value" {
    var buffer: [written_bind.len]u8 = undefined;
    var writer = Writer.init(&buffer);
    try write_bind(&writer);
    try testing.expectEqualSlices(u8, written_bind, writer.written());
}

test "a bind of parameters that are in their form on the wire is the same, or it writes nothing" {
    const encoded = "\x00\x00\x00\x02ab\xff\xff\xff\xff\x00\x00\x00\x00";
    var buffer: [written_bind.len]u8 = undefined;
    var writer = Writer.init(&buffer);
    try bind_encoded(&writer, "s1", encoded, parameters.len);
    try testing.expectEqualSlices(u8, written_bind, writer.written());
    writer.index = 0;
    try testing.expectError(error.ZeroByteInText, bind_encoded(&writer, "s\x00", encoded, parameters.len));
    for (0..written_bind.len) |size| {
        var short = Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, bind_encoded(&short, "s1", encoded, parameters.len));
        try testing.expectEqual(0, short.written().len);
    }
}

test "a bind with no space writes nothing" {
    var buffer: [written_bind.len]u8 = undefined;
    for (0..written_bind.len) |size| {
        var writer = Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, write_bind(&writer));
        try testing.expectEqual(@as(usize, 0), writer.written().len);
    }
}
