//! One value of a type that is no array (docs/design.md §11), and its binary form.
const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const Timestamp = @import("timestamp.zig").Timestamp;
const TypeId = @import("type_id.zig").TypeId;
const Uuid = @import("uuid.zig").Uuid;
const utf8 = stdx.unicode.utf8;

/// A `bytea`. A type of its own keeps it apart from a text.
pub const Bytes = struct { bytes: []const u8 };

/// A `jsonb`, as the text of its JSON. PostgreSQL checks the JSON, and this library does not.
pub const Jsonb = struct { text: []const u8 };

pub const ReadError = core.Reader.Error || Timestamp.Error || error{
    /// A text is not UTF-8, which the session asked for.
    InvalidUtf8,
    /// The value is NULL, and the type of its field is not optional.
    UnexpectedNull,
    /// The array has two dimensions or more.
    ArrayHasDimensions,
};

pub const WriteError = core.Writer.Error || Timestamp.Error || error{InvalidUtf8};

const Kind = enum { bool, int2, int4, int8, float8, text, bytea, uuid, timestamptz, jsonb };

fn kind_of(comptime Scalar: type) ?Kind {
    return switch (Scalar) {
        bool => .bool,
        i16 => .int2,
        i32 => .int4,
        i64 => .int8,
        f64 => .float8,
        []const u8 => .text,
        Bytes => .bytea,
        Uuid => .uuid,
        Timestamp => .timestamptz,
        Jsonb => .jsonb,
        else => null,
    };
}

pub fn is_scalar(comptime Type: type) bool {
    return kind_of(Type) != null;
}

/// The types of PostgreSQL that `Scalar` holds. A parameter has the first one, unless the server chose
/// another of them.
pub fn type_ids(comptime Scalar: type) []const TypeId {
    return switch (kind_of(Scalar).?) {
        .bool => &.{.bool},
        .int2 => &.{.int2},
        .int4 => &.{.int4},
        .int8 => &.{.int8},
        .float8 => &.{.float8},
        .text => &.{ .text, .varchar, .bpchar, .name },
        .bytea => &.{.bytea},
        .uuid => &.{.uuid},
        .timestamptz => &.{.timestamptz},
        .jsonb => &.{.jsonb},
    };
}

/// The types of an array of `Scalar`, in the order of `type_ids`.
pub fn array_type_ids(comptime Scalar: type) []const TypeId {
    return switch (kind_of(Scalar).?) {
        .bool => &.{.bool_array},
        .int2 => &.{.int2_array},
        .int4 => &.{.int4_array},
        .int8 => &.{.int8_array},
        .float8 => &.{.float8_array},
        .text => &.{ .text_array, .varchar_array, .bpchar_array, .name_array },
        .bytea => &.{.bytea_array},
        .uuid => &.{.uuid_array},
        .timestamptz => &.{.timestamptz_array},
        .jsonb => &.{.jsonb_array},
    };
}

/// The value that `bytes` holds. A text, a `bytea` and a `jsonb` are slices of `bytes`.
pub fn read(comptime Scalar: type, bytes: []const u8) ReadError!Scalar {
    return switch (comptime kind_of(Scalar).?) {
        .bool => read_bool(bytes),
        .int2, .int4, .int8 => read_int(Scalar, bytes),
        .float8 => @bitCast(try read_int(u64, bytes)),
        .text => read_text(bytes),
        .bytea => .{ .bytes = bytes },
        .uuid => read_uuid(bytes),
        .timestamptz => Timestamp.from_postgres(try read_int(i64, bytes)),
        .jsonb => read_jsonb(bytes),
    };
}

fn read_bool(bytes: []const u8) ReadError!bool {
    return switch (try read_int(u8, bytes)) {
        @intFromBool(false) => false,
        @intFromBool(true) => true,
        else => error.Malformed,
    };
}

fn read_int(comptime Int: type, bytes: []const u8) ReadError!Int {
    var reader = core.Reader.init(bytes);
    const number = try reader.int(Int);
    try reader.finish();
    return number;
}

fn read_text(bytes: []const u8) ReadError![]const u8 {
    return if (is_utf8(bytes)) bytes else error.InvalidUtf8;
}

fn read_uuid(bytes: []const u8) ReadError!Uuid {
    if (bytes.len != constants.uuid_bytes) return error.Malformed;
    return .{ .bytes = bytes[0..constants.uuid_bytes].* };
}

fn read_jsonb(bytes: []const u8) ReadError!Jsonb {
    var reader = core.Reader.init(bytes);
    if (try reader.int(u8) != constants.jsonb_version) return error.Malformed;
    return .{ .text = try read_text(reader.rest()) };
}

/// Writes the length of the value, then its bytes. A write that fails writes nothing.
pub fn write(comptime Scalar: type, writer: *core.Writer, scalar: Scalar) WriteError!void {
    return switch (comptime kind_of(Scalar).?) {
        .bool => write_int(u8, writer, @intFromBool(scalar)),
        .int2, .int4, .int8 => write_int(Scalar, writer, scalar),
        .float8 => write_int(u64, writer, @bitCast(scalar)),
        .text => write_text(writer, scalar),
        .bytea => writer.value(scalar.bytes),
        .uuid => writer.value(&scalar.bytes),
        .timestamptz => write_int(i64, writer, try scalar.to_postgres()),
        .jsonb => write_jsonb(writer, scalar.text),
    };
}

fn write_int(comptime Int: type, writer: *core.Writer, number: Int) WriteError!void {
    var bytes: [@divExact(@bitSizeOf(Int), @bitSizeOf(u8))]u8 = undefined;
    std.mem.writeInt(Int, &bytes, number, .big);
    try writer.value(&bytes);
}

fn write_text(writer: *core.Writer, text: []const u8) WriteError!void {
    if (!is_utf8(text)) return error.InvalidUtf8;
    try writer.value(text);
}

fn write_jsonb(writer: *core.Writer, text: []const u8) WriteError!void {
    if (!is_utf8(text)) return error.InvalidUtf8;
    const version_bytes = @sizeOf(@TypeOf(constants.jsonb_version));
    if (text.len > core.limits.value_bytes_max - version_bytes) return error.NoSpaceLeft;
    const start = writer.index;
    errdefer writer.index = start;
    try writer.int(i32, @intCast(version_bytes + text.len));
    try writer.int(u8, constants.jsonb_version);
    try writer.put(text);
}

/// RFC 3629. It uses the vectors that each CPU of the target has. The wider ones need the program's CPU
/// features, and they matter for long texts alone.
fn is_utf8(text: []const u8) bool {
    return utf8.is_valid(text, .{});
}

// Tests. The bytes come from the `_send` functions of PostgreSQL 16, such as `int8send`.

const testing = std.testing;
const longest_bytes: usize = 64;

/// The value writes as `bytes` after their length, reads back from them, and writes nothing where the
/// room is one byte too small.
fn expect_bytes(comptime Scalar: type, scalar: Scalar, bytes: []const u8) !void {
    var buffer: [longest_bytes]u8 = undefined;
    const written_bytes = @sizeOf(i32) + bytes.len;
    var writer = core.Writer.init(buffer[0..written_bytes]);
    try write(Scalar, &writer, scalar);
    var reader = core.Reader.init(writer.written());
    try testing.expectEqualSlices(u8, bytes, (try reader.value()).?);
    try testing.expectEqualDeep(scalar, try read(Scalar, bytes));
    for (0..written_bytes) |room| {
        var short = core.Writer.init(buffer[0..room]);
        try testing.expectError(error.NoSpaceLeft, write(Scalar, &short, scalar));
        try testing.expectEqual(@as(usize, 0), short.index);
    }
}

test "each number has the bytes that PostgreSQL gives it" {
    try expect_bytes(bool, true, "\x01");
    try expect_bytes(bool, false, "\x00");
    try expect_bytes(i16, -2, "\xff\xfe");
    try expect_bytes(i32, -2, "\xff\xff\xff\xfe");
    try expect_bytes(i64, 1_234_567_890_123_456_789, "\x11\x22\x10\xf4\x7d\xe9\x81\x15");
    try expect_bytes(f64, -1.5, "\xbf\xf8\x00\x00\x00\x00\x00\x00");
    try expect_bytes(Timestamp, .{ .unix_microseconds = 0 }, "\xff\xfc\xa2\xfe\xc4\xc8\x20\x00");
    try expect_bytes(Timestamp, .infinity, "\x7f\xff\xff\xff\xff\xff\xff\xff");
    try expect_bytes(Timestamp, .negative_infinity, "\x80\x00\x00\x00\x00\x00\x00\x00");
}

test "the ends of each integer keep their value" {
    inline for (.{ i16, i32, i64 }) |Int| {
        for ([_]Int{ std.math.minInt(Int), -1, 0, 1, std.math.maxInt(Int) }) |number| {
            var bytes: [@sizeOf(Int)]u8 = undefined;
            std.mem.writeInt(Int, &bytes, number, .big);
            try expect_bytes(Int, number, &bytes);
        }
    }
}

test "a float keeps each of its bits" {
    for ([_]u64{ 0x7ff8000000000000, 0xfff8000000000001, 0x7ff0000000000000, 0x8000000000000000, 1 }) |bits| {
        var buffer: [longest_bytes]u8 = undefined;
        var writer = core.Writer.init(&buffer);
        try write(f64, &writer, @bitCast(bits));
        const back = try read(f64, writer.written()[@sizeOf(i32)..]);
        try testing.expectEqual(bits, @as(u64, @bitCast(back)));
    }
}

test "each value of bytes has the bytes that PostgreSQL gives it" {
    try expect_bytes([]const u8, "h\u{e9}", "h\xc3\xa9");
    try expect_bytes([]const u8, "", "");
    try expect_bytes(Bytes, .{ .bytes = "\x00\xff" }, "\x00\xff");
    try expect_bytes(Bytes, .{ .bytes = "" }, "");
    try expect_bytes(Uuid, try .parse("00112233-4455-6677-8899-aabbccddeeff"), "\x00\x11\x22\x33\x44\x55\x66\x77\x88\x99\xaa\xbb\xcc\xdd\xee\xff");
    try expect_bytes(Jsonb, .{ .text = "{\"a\": [1, null]}" }, "\x01{\"a\": [1, null]}");
}

test "a value of the wrong size or the wrong bytes is malformed" {
    try testing.expectError(error.Malformed, read(bool, "\x02"));
    try testing.expectError(error.Malformed, read(bool, ""));
    try testing.expectError(error.Malformed, read(bool, "\x01\x00"));
    try testing.expectError(error.Malformed, read(i16, "\x00"));
    try testing.expectError(error.Malformed, read(i64, "\x00\x00\x00\x01"));
    try testing.expectError(error.Malformed, read(i32, "\x00\x00\x00\x00\x01"));
    try testing.expectError(error.Malformed, read(f64, "\x00" ** 9));
    try testing.expectError(error.Malformed, read(Timestamp, "\x00" ** 7));
    try testing.expectError(error.Malformed, read(Uuid, "\x00" ** 15));
    try testing.expectError(error.Malformed, read(Uuid, "\x00" ** 17));
    try testing.expectError(error.Malformed, read(Jsonb, ""));
    try testing.expectError(error.Malformed, read(Jsonb, "\x02{}"));
    try testing.expectError(error.TimestampOutOfRange, read(Timestamp, "\x7f\xff\xff\x5b\xb3\xb2\x9f\xff"));
}

test "a text and a jsonb are UTF-8 in both directions" {
    var buffer: [longest_bytes]u8 = undefined;
    for ([_][]const u8{ "\xc3", "a\xff", "\xed\xa0\x80", "\xc0\x80" }) |text| {
        var writer = core.Writer.init(&buffer);
        try testing.expectError(error.InvalidUtf8, write([]const u8, &writer, text));
        try testing.expectError(error.InvalidUtf8, write(Jsonb, &writer, .{ .text = text }));
        try testing.expectEqual(@as(usize, 0), writer.index);
        try testing.expectError(error.InvalidUtf8, read([]const u8, text));
    }
    try testing.expectError(error.InvalidUtf8, read(Jsonb, "\x01\"\xff\""));
}
