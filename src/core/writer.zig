//! Writes the fields of a message into a buffer that the caller owns. Each write checks the space
//! first. A write that fails writes nothing.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const string_len = @import("reader.zig").string_len;

/// The length that comes before each value.
const length_bytes: usize = @sizeOf(i32);

pub const Writer = struct {
    buffer: []u8,
    index: usize = 0,

    /// The buffer has no space for the field.
    pub const Error = error{NoSpaceLeft};
    /// The same, or the text holds a zero byte. The protocol ends a string with one, so the server
    /// would read the rest of the text as the next field.
    pub const StringError = Error || error{ZeroByteInText};

    pub fn init(buffer: []u8) Writer {
        return .{ .buffer = buffer };
    }

    /// What the writer has written so far.
    pub fn written(self: *const Writer) []const u8 {
        assert(self.index <= self.buffer.len);
        return self.buffer[0..self.index];
    }

    /// The next `count` bytes of the buffer, which the caller then writes.
    pub fn reserve(self: *Writer, count: usize) Error![]u8 {
        assert(self.index <= self.buffer.len);
        const free = self.buffer[self.index..];
        if (count > free.len) return error.NoSpaceLeft;
        self.index += count;
        return free[0..count];
    }

    pub fn put(self: *Writer, bytes: []const u8) Error!void {
        @memcpy(try self.reserve(bytes.len), bytes);
    }

    /// Writes an integer, its most significant byte first.
    pub fn int(self: *Writer, comptime Int: type, number: Int) Error!void {
        const width = @divExact(@bitSizeOf(Int), @bitSizeOf(u8));
        const field = try self.reserve(width);
        std.mem.writeInt(Int, field[0..width], number, .big);
    }

    /// Writes a floating-point number of 16, 32 or 64 bits, its most significant byte first.
    pub fn float(self: *Writer, comptime Float: type, number: Float) Error!void {
        const Bits = @Int(.unsigned, @bitSizeOf(Float));
        try self.int(Bits, @bitCast(number));
    }

    /// Writes a text and the zero byte that ends it.
    pub fn string(self: *Writer, text: []const u8) StringError!void {
        if (string_len(text) != null) return error.ZeroByteInText;
        const field = try self.reserve(text.len + 1);
        @memcpy(field[0..text.len], text);
        field[text.len] = constants.string_end;
    }

    /// Writes a value: its length, then its bytes.
    pub fn value(self: *Writer, bytes: []const u8) Error!void {
        const free = self.buffer[self.index..];
        // Loads are values, so this looks at the end of the buffer once for both parts.
        if (free.len < length_bytes or bytes.len > @min(free.len - length_bytes, limits.value_bytes_max)) return error.NoSpaceLeft;
        std.mem.writeInt(i32, free[0..length_bytes], @intCast(bytes.len), .big);
        @memcpy(free[length_bytes..][0..bytes.len], bytes);
        self.index += length_bytes + bytes.len;
    }

    /// Writes an integer as a value: its length, then its bytes, the most significant one first.
    pub fn int_value(self: *Writer, comptime Int: type, number: Int) Error!void {
        const width = @divExact(@bitSizeOf(Int), @bitSizeOf(u8));
        const free = self.buffer[self.index..];
        if (free.len < length_bytes + width) return error.NoSpaceLeft;
        std.mem.writeInt(i32, free[0..length_bytes], width, .big);
        std.mem.writeInt(Int, free[length_bytes..][0..width], number, .big);
        self.index += length_bytes + width;
    }

    /// Writes NULL in place of a value.
    pub fn null_value(self: *Writer) Error!void {
        try self.int(i32, constants.null_length);
    }

    /// Starts a value whose length is known only at its end. `end_value` takes what this returns.
    pub fn start_value(self: *Writer) Error!usize {
        try self.int(i32, 0);
        return self.index;
    }

    /// Writes the length of the value that `start_value` started. It fails when the value is longer than PostgreSQL allows.
    pub fn end_value(self: *Writer, start: usize) Error!void {
        assert(start >= @sizeOf(i32) and start <= self.index);
        const len = self.index - start;
        if (len > limits.value_bytes_max) return error.NoSpaceLeft;
        self.overwrite_int(i32, start - @sizeOf(i32), @intCast(len));
    }

    /// Writes an integer over bytes that the writer has written, such as a length that comes before
    /// what it counts.
    pub fn overwrite_int(self: *Writer, comptime Int: type, index: usize, number: Int) void {
        const width = @divExact(@bitSizeOf(Int), @bitSizeOf(u8));
        assert(index <= self.index and width <= self.index - index);
        std.mem.writeInt(Int, self.buffer[index..][0..width], number, .big);
    }
};

// Tests.

const testing = std.testing;

test "a writer writes each field in order" {
    var buffer: [16]u8 = undefined;
    var writer = Writer.init(&buffer);
    try writer.int(i32, 0);
    try writer.string("ab");
    try writer.int(i16, -2);
    try writer.put(&.{ 9, 8 });
    writer.overwrite_int(i32, 0, 0x01020304);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 'a', 'b', 0, 0xff, 0xfe, 9, 8 }, writer.written());
}

test "a writer writes a floating-point number of each size" {
    var buffer: [15]u8 = undefined;
    var writer = Writer.init(&buffer);
    try writer.float(f16, 1.5);
    try writer.float(f32, -1);
    try writer.float(f64, 1.5);
    try testing.expectError(error.NoSpaceLeft, writer.float(f16, 1.5));
    try testing.expectEqualStrings("\x3e\x00" ++ "\xbf\x80\x00\x00" ++ "\x3f\xf8\x00\x00\x00\x00\x00\x00", writer.written());
}

test "a write with no space fails and writes nothing" {
    var buffer: [3]u8 = .{ 7, 7, 7 };
    var writer = Writer.init(&buffer);
    try testing.expectError(error.NoSpaceLeft, writer.int(u32, 1));
    try testing.expectError(error.NoSpaceLeft, writer.string("abc"));
    try testing.expectError(error.NoSpaceLeft, writer.put(&.{ 1, 2, 3, 4 }));
    try testing.expectEqual(@as(usize, 0), writer.written().len);
    try testing.expectEqualSlices(u8, &.{ 7, 7, 7 }, &buffer);
    try writer.string("ab");
    try testing.expectEqualSlices(u8, "ab\x00", writer.written());
}

test "a text with a zero byte is refused" {
    var buffer: [8]u8 = undefined;
    var writer = Writer.init(&buffer);
    try testing.expectError(error.ZeroByteInText, writer.string("a\x00b"));
    try testing.expectEqual(@as(usize, 0), writer.written().len);
}

test "a value has its length before it, and one with no space writes nothing" {
    const expected = "\x00\x00\x00\x02ab\xff\xff\xff\xff";
    var buffer: [expected.len]u8 = undefined;
    var writer = Writer.init(&buffer);
    try writer.value("ab");
    try writer.null_value();
    try testing.expectEqualSlices(u8, expected, writer.written());
    for (0..expected.len - 4) |size| {
        var short = Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, short.value("ab"));
        try testing.expectEqual(@as(usize, 0), short.written().len);
    }
    for (0..length_bytes) |free_bytes| {
        var short = Writer.init(buffer[0..free_bytes]);
        try testing.expectError(error.NoSpaceLeft, short.value(""));
    }
}

test "a value whose length no Int32 counts does not fit" {
    var byte: [1]u8 = undefined;
    const many: [*]u8 = &byte;
    const len = limits.value_bytes_max + 1;
    // The lengths alone decide, so no byte behind the first one is read or written.
    var writer = Writer.init(many[0 .. 2 * len]);
    try testing.expectError(error.NoSpaceLeft, writer.value(many[0..len]));
    try testing.expectEqual(0, writer.index);
}

test "a value that ends has its length before it, and one inside it has its own" {
    var buffer: [16]u8 = undefined;
    var writer = Writer.init(&buffer);
    const whole = try writer.start_value();
    try writer.int(u8, 1);
    const part = try writer.start_value();
    try writer.put("ab");
    try writer.end_value(part);
    try writer.end_value(whole);
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x07\x01\x00\x00\x00\x02ab", writer.written());
}

test "a value that ends too late does not fit" {
    var bytes: [length_bytes]u8 = @splat(0);
    const many: [*]u8 = &bytes;
    // Only the length is written, so no byte behind it is read or written.
    for ([_]usize{ limits.value_bytes_max, limits.value_bytes_max + 1 }) |len| {
        var writer: Writer = .{ .buffer = many[0 .. length_bytes + len], .index = length_bytes + len };
        const end = writer.end_value(length_bytes);
        if (len == limits.value_bytes_max) try end else try testing.expectError(error.NoSpaceLeft, end);
    }
}

test "an integer as a value is the same as its bytes as one" {
    const expected = "\x00\x00\x00\x04\xff\xff\xff\xfe\x00\x00\x00\x01\x07";
    var buffer: [expected.len]u8 = undefined;
    var writer = Writer.init(&buffer);
    try writer.int_value(i32, -2);
    try writer.int_value(u8, 7);
    try testing.expectEqualSlices(u8, expected, writer.written());
    for (0..length_bytes + @sizeOf(i32)) |free_bytes| {
        var short = Writer.init(buffer[0..free_bytes]);
        try testing.expectError(error.NoSpaceLeft, short.int_value(i32, -2));
        try testing.expectEqual(0, short.index);
    }
}
