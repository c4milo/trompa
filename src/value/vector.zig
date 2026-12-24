//! The vectors of pgvector, and their binary form: the count of the numbers, two bytes that are zero, then each number
//! (pgvector's source, src/vector.c, `vector_send`, and src/halfvec.c, `halfvec_send`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const scalar = @import("scalar.zig");

/// A `vector`, whose numbers have 32 bits.
pub const Vector = VectorOf(f32, "vector");

/// A `halfvec`, whose numbers have 16 bits.
pub const HalfVector = VectorOf(f16, "halfvec");

fn VectorOf(comptime Number: type, comptime type_name: []const u8) type {
    return struct {
        internal: union(enum) {
            /// What the program wrote.
            numbers: []const Number,
            /// What a server sent: the bytes of each number.
            bytes: []const u8,
        },

        const Self = @This();
        const number_bytes: usize = @sizeOf(Number);
        pub const postgres_type = type_name;

        pub fn from(numbers: []const Number) Self {
            return .{ .internal = .{ .numbers = numbers } };
        }

        /// The count of the numbers, which pgvector calls the dimensions.
        pub fn count(self: *const Self) usize {
            return switch (self.internal) {
                .numbers => |numbers| numbers.len,
                .bytes => |bytes| @divExact(bytes.len, number_bytes),
            };
        }

        pub fn at(self: *const Self, index: usize) Number {
            assert(index < self.count());
            return switch (self.internal) {
                .numbers => |numbers| numbers[index],
                .bytes => |bytes| number_at(Number, bytes, index),
            };
        }

        /// Copies each number. `numbers` has the length `count`.
        pub fn copy_to(self: *const Self, numbers: []Number) void {
            assert(numbers.len == self.count());
            switch (self.internal) {
                .numbers => |own| @memcpy(numbers, own),
                .bytes => |bytes| read_numbers(Number, bytes, numbers),
            }
        }

        pub fn from_postgres(bytes: []const u8) scalar.ReadError!Self {
            var reader = core.Reader.init(bytes);
            const numbers = try reader.int(u16);
            if (try reader.int(u16) != constants.vector_unused) return error.Malformed;
            if (reader.rest().len != @as(usize, numbers) * number_bytes) return error.Malformed;
            return .{ .internal = .{ .bytes = reader.rest() } };
        }

        pub fn to_postgres(self: *const Self, writer: *core.Writer) scalar.WriteError!void {
            // PostgreSQL reads the count as an Int16.
            try writer.int(i16, std.math.cast(i16, self.count()) orelse return error.VectorTooLong);
            try writer.int(u16, constants.vector_unused);
            switch (self.internal) {
                .numbers => |numbers| try write_numbers(Number, writer, numbers),
                .bytes => |bytes| try writer.put(bytes),
            }
        }
    };
}

/// The number at a place among the bytes that a server sent.
fn number_at(comptime Number: type, bytes: []const u8, index: usize) Number {
    var reader = core.Reader.init(bytes[index * @sizeOf(Number) ..][0..@sizeOf(Number)]);
    return reader.float(Number) catch unreachable;
}

fn read_numbers(comptime Number: type, bytes: []const u8, numbers: []Number) void {
    for (numbers, 0..) |*number, index| number.* = number_at(Number, bytes, index);
}

fn write_numbers(comptime Number: type, writer: *core.Writer, numbers: []const Number) core.Writer.Error!void {
    for (numbers) |number| try writer.float(Number, number);
}

// Tests. The bytes are those that `vector_send` and `halfvec_send` of pgvector 0.8 write.

const testing = std.testing;
const longest_bytes: usize = 64;

fn expect_vector(comptime Type: type, comptime Number: type, numbers: []const Number, bytes: []const u8) !void {
    const written: Type = .from(numbers);
    const sent: Type = try .from_postgres(bytes);
    for ([_]*const Type{ &written, &sent }) |vector| {
        var buffer: [longest_bytes]u8 = undefined;
        var writer = core.Writer.init(&buffer);
        try vector.to_postgres(&writer);
        try testing.expectEqualSlices(u8, bytes, writer.written());
        try testing.expectEqual(numbers.len, vector.count());
        var copy: [longest_bytes]Number = undefined;
        vector.copy_to(copy[0..numbers.len]);
        try testing.expectEqualSlices(Number, numbers, copy[0..numbers.len]);
        for (numbers, 0..) |number, index| try testing.expectEqual(number, vector.at(index));
    }
    for (0..bytes.len) |end| try testing.expectError(error.Malformed, Type.from_postgres(bytes[0..end]));
}

test "a vector has its numbers in order, from the program and from a server" {
    try expect_vector(Vector, f32, &.{ 1, -1.5 }, "\x00\x02\x00\x00\x3f\x80\x00\x00\xbf\xc0\x00\x00");
    try expect_vector(HalfVector, f16, &.{ 1, -1.5, 65_504 }, "\x00\x03\x00\x00\x3c\x00\xbe\x00\x7b\xff");
}

test "a vector whose count does not fit its bytes is malformed" {
    const inputs = [_][]const u8{
        "\x00\x01\x00\x00\x3f\x80\x00\x00\xbf\xc0\x00\x00",
        "\xff\xff\x00\x00\x3f\x80\x00\x00",
        // The bytes that are not in use are not zero.
        "\x00\x01\x00\x01\x3f\x80\x00\x00",
    };
    for (inputs) |input| try testing.expectError(error.Malformed, Vector.from_postgres(input));
}

test "a vector with more numbers than an Int16 counts is refused" {
    const numbers: [std.math.maxInt(i16) + 1]f32 = @splat(0);
    var writer = core.Writer.init(&.{});
    try testing.expectError(error.VectorTooLong, Vector.from(&numbers).to_postgres(&writer));
    try testing.expectError(error.NoSpaceLeft, Vector.from(numbers[1..]).to_postgres(&writer));
}
