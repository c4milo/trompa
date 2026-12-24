//! Reads the fields of a message from bytes that a server sent. Each read checks the end first, so no
//! input can make it read past the end. A read that fails takes nothing.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

pub const Reader = struct {
    /// The bytes that no read has taken.
    left: []const u8,

    /// The bytes end before the field does, or the field breaks its format.
    pub const Error = error{Malformed};

    pub fn init(bytes: []const u8) Reader {
        return .{ .left = bytes };
    }

    /// The bytes that no read has taken.
    pub fn rest(self: *const Reader) []const u8 {
        return self.left;
    }

    /// The next `count` bytes.
    pub fn take(self: *Reader, count: usize) Error![]const u8 {
        const left = self.left;
        if (count > left.len) return error.Malformed;
        self.left = left[count..];
        return left[0..count];
    }

    /// The next integer, whose most significant byte is first (protocol.sgml, "Message Data Types").
    pub fn int(self: *Reader, comptime Int: type) Error!Int {
        const width = @divExact(@bitSizeOf(Int), @bitSizeOf(u8));
        const bytes = try self.take(width);
        return std.mem.readInt(Int, bytes[0..width], .big);
    }

    /// The next floating-point number of 16, 32 or 64 bits, whose most significant byte is first.
    pub fn float(self: *Reader, comptime Float: type) Error!Float {
        return @bitCast(try self.int(@Int(.unsigned, @bitSizeOf(Float))));
    }

    /// The next string, without the zero byte that ends it.
    pub fn string(self: *Reader) Error![]const u8 {
        const left = self.left;
        const len = string_len(left) orelse return error.Malformed;
        assert(len < left.len);
        self.left = left[len + 1 ..];
        return left[0..len];
    }

    /// The next value: its length, then its bytes (protocol.sgml, "DataRow"). Null is NULL, which has no
    /// bytes.
    pub fn value(self: *Reader) Error!?[]const u8 {
        // Rows are values, so this looks at the end once for the length and once for the bytes.
        const left = self.left;
        if (left.len < @sizeOf(i32)) return error.Malformed;
        const length = std.mem.readInt(i32, left[0..@sizeOf(i32)], .big);
        const after = left[@sizeOf(i32)..];
        if (length < 0) {
            if (length != constants.null_length) return error.Malformed;
            self.left = after;
            return null;
        }
        const count: usize = @intCast(length);
        if (count > after.len) return error.Malformed;
        self.left = after[count..];
        return after[0..count];
    }

    /// The bytes of the next value, when it has exactly `count`. Null says that it does not, or that it is not whole: it takes
    /// nothing then, and `value` says what is there. The length and the bytes get one look at the end.
    pub fn sized_value(self: *Reader, comptime count: usize) ?*const [count]u8 {
        const left = self.left;
        if (left.len < @sizeOf(i32) + count) return null;
        if (std.mem.readInt(i32, left[0..@sizeOf(i32)], .big) != count) return null;
        self.left = left[@sizeOf(i32) + count ..];
        return left[@sizeOf(i32)..][0..count];
    }

    /// Fails when a byte is left: a message holds its fields and no more.
    pub fn finish(self: *const Reader) Error!void {
        if (self.left.len != 0) return error.Malformed;
    }
};

/// The length of the string at the start of `bytes`, or null when no zero byte ends it.
pub fn string_len(bytes: []const u8) ?usize {
    var index: usize = 0;
    while (index < bytes.len) : (index += 1) {
        if (bytes[index] == constants.string_end) return index;
    }
    return null;
}

// Tests.

const testing = std.testing;

test "a reader takes each field in order and ends at the last byte" {
    var reader = Reader.init(&.{ 0x01, 0x02, 'a', 'b', 0, 0xff, 0xff, 0xff, 0xff, 7, 8 });
    try testing.expectEqual(@as(u16, 0x0102), try reader.int(u16));
    try testing.expectEqualStrings("ab", try reader.string());
    try testing.expectEqual(@as(i32, -1), try reader.int(i32));
    try testing.expectError(error.Malformed, reader.finish());
    try testing.expectEqualSlices(u8, &.{ 7, 8 }, try reader.take(2));
    try reader.finish();
}

test "a reader takes a floating-point number of each size" {
    var reader = Reader.init("\x3e\x00" ++ "\xbf\x80\x00\x00" ++ "\x3f\xf8\x00\x00\x00\x00\x00\x00" ++ "\x3e");
    try testing.expectEqual(1.5, try reader.float(f16));
    try testing.expectEqual(-1, try reader.float(f32));
    try testing.expectEqual(1.5, try reader.float(f64));
    try testing.expectError(error.Malformed, reader.float(f16));
    try testing.expectEqualStrings("\x3e", reader.left);
}

test "a read past the end fails and takes nothing" {
    var reader = Reader.init(&.{ 1, 2, 3 });
    try testing.expectError(error.Malformed, reader.int(u32));
    try testing.expectError(error.Malformed, reader.take(4));
    try testing.expectError(error.Malformed, reader.string());
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, try reader.take(3));
    try testing.expectEqual(@as(usize, 0), (try reader.take(0)).len);
    try testing.expectError(error.Malformed, reader.int(u8));
}

test "a string can be empty, and its end is the first zero byte" {
    var reader = Reader.init(&.{ 0, 'x', 0, 0 });
    try testing.expectEqualStrings("", try reader.string());
    try testing.expectEqualStrings("x", try reader.string());
    try testing.expectEqualStrings("", try reader.string());
    try reader.finish();
}

test "a value is its length and its bytes, and NULL is apart from an empty value" {
    var reader = Reader.init("\x00\x00\x00\x02ab\xff\xff\xff\xff\x00\x00\x00\x00");
    try testing.expectEqualStrings("ab", (try reader.value()).?);
    try testing.expectEqual(@as(?[]const u8, null), try reader.value());
    try testing.expectEqualStrings("", (try reader.value()).?);
    try reader.finish();
}

test "a value of one size is the next value, or it takes nothing" {
    var reader = Reader.init("\x00\x00\x00\x02ab\x00\x00\x00\x02c");
    try testing.expectEqual(null, reader.sized_value(1));
    try testing.expectEqual(null, reader.sized_value(3));
    try testing.expectEqualStrings("ab", reader.sized_value(2).?);
    // The length is right, and the last byte is not there.
    try testing.expectEqual(null, reader.sized_value(2));
    try testing.expectEqualStrings("\x00\x00\x00\x02c", reader.left);
}

test "a value that is cut or has a negative length fails and takes nothing" {
    const inputs = [_][]const u8{ "", "\x00\x00\x00", "\x00\x00\x00\x02a", "\xff\xff\xff\xfeab", "\x80\x00\x00\x00" };
    for (inputs) |input| {
        var reader = Reader.init(input);
        try testing.expectError(error.Malformed, reader.value());
        try testing.expectEqualStrings(input, reader.left);
    }
}
