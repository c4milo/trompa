//! Writes a "Bind" message (protocol.sgml): the parameters of a prepared statement. It binds them to the
//! unnamed portal, with each parameter and each result in binary.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const Writer = core.Writer;
const client = @import("client.zig");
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

    /// The next `count` parameters, which `bytes` holds with the length of each before it.
    pub fn encoded_values(self: *Bind, bytes: []const u8, count: u16) Writer.Error!void {
        assert(count <= self.parameters_left);
        assert(row.values_are_whole(bytes, count));
        try self.message.writer.put(bytes);
        self.parameters_left -= count;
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

test "a bind takes parameters that are already in their form on the wire" {
    var buffer: [written_bind.len]u8 = undefined;
    var writer = Writer.init(&buffer);
    var bind = try Bind.begin(&writer, "s1", parameters.len);
    try bind.encoded_values("\x00\x00\x00\x02ab\xff\xff\xff\xff", 2);
    try bind.encoded_values("\x00\x00\x00\x00", 1);
    try bind.end();
    try testing.expectEqualSlices(u8, written_bind, writer.written());
}

test "a bind with no room writes nothing" {
    var buffer: [written_bind.len]u8 = undefined;
    for (0..written_bind.len) |room| {
        var writer = Writer.init(buffer[0..room]);
        try testing.expectError(error.NoSpaceLeft, write_bind(&writer));
        try testing.expectEqual(@as(usize, 0), writer.written().len);
    }
}
