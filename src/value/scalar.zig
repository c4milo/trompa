//! One value of a type that is no array (docs/design.md §11), and its binary form.
const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const composite = @import("composite.zig");
const Date = @import("date.zig").Date;
const Inet = @import("inet.zig").Inet;
const Interval = @import("interval.zig").Interval;
const LocalTimestamp = @import("timestamp.zig").LocalTimestamp;
const named_type = @import("named_type.zig");
const range = @import("range.zig");
const Numeric = @import("numeric.zig").Numeric;
const Time = @import("time.zig").Time;
const Timestamp = @import("timestamp.zig").Timestamp;
const TypeId = @import("type_id.zig").TypeId;
const Uuid = @import("uuid.zig").Uuid;
const utf8 = stdx.unicode.utf8;

/// A `bytea`. A type of its own keeps it apart from a text.
pub const Bytes = struct { bytes: []const u8 };

/// A `jsonb`, as the text of its JSON. PostgreSQL checks the JSON, and this library does not.
pub const Jsonb = struct { text: []const u8 };

/// A `json`, as its text. PostgreSQL keeps each space of it, and a `jsonb` is quicker to search.
pub const Json = struct { text: []const u8 };

pub const ReadError = core.Reader.Error || Timestamp.Error || Date.Error || Numeric.Error || error{
    /// A text is not UTF-8, which the session asked for.
    InvalidUtf8,
    /// The value is NULL, and the type of its field is not optional.
    UnexpectedNull,
    /// The array has two dimensions or more.
    ArrayHasDimensions,
    /// The Zig enum has no field with the name that the server sent.
    UnknownEnumLabel,
    /// The value of a composite type has other attributes than the struct. For a type with a name, someone changed the type
    /// after the connection prepared the statement.
    WrongAttributes,
};

pub const WriteError = core.Writer.Error || Timestamp.Error || Date.Error || Time.Error || Numeric.Error || Inet.Error || error{
    InvalidUtf8,
    /// A vector has more than 32,767 numbers. pgvector itself takes 16,000 at most.
    VectorTooLong,
};

/// PostgreSQL's name for the type. A `label` is a value of an enum that someone made. An `own` type reads and writes its bytes
/// with functions of its own.
const Kind = enum { bool, int2, int4, int8, oid, float4, float8, numeric, text, label, bytea, uuid, date, time, timestamp, timestamptz, interval, json, jsonb, inet, range, composite, record, own };

fn kind_of(comptime Scalar: type) ?Kind {
    return switch (Scalar) {
        bool => .bool,
        i16 => .int2,
        i32 => .int4,
        i64 => .int8,
        u32 => .oid,
        f32 => .float4,
        f64 => .float8,
        Numeric => .numeric,
        []const u8 => .text,
        Bytes => .bytea,
        Uuid => .uuid,
        Date => .date,
        Time => .time,
        LocalTimestamp => .timestamp,
        Timestamp => .timestamptz,
        Interval => .interval,
        Json => .json,
        Jsonb => .jsonb,
        Inet => .inet,
        else => other_kind_of(Scalar),
    };
}

fn other_kind_of(comptime Scalar: type) ?Kind {
    if (named_type.kind_of(Scalar)) |kind| return @field(Kind, @tagName(kind));
    if (range.type_name(Scalar) != null) return .range;
    // A type with a name that is none of these holds nothing.
    return if (is_label(Scalar) and named_type.name_of(Scalar) == null) .label else null;
}

/// Whether the type is an enum whose fields are its only values. Another value has no name to send.
pub fn is_label(comptime Type: type) bool {
    return switch (@typeInfo(Type)) {
        .@"enum" => |info| info.is_exhaustive,
        else => false,
    };
}

pub fn is_scalar(comptime Type: type) bool {
    return kind_of(Type) != null;
}

/// The types of PostgreSQL that `Scalar` holds. A parameter has the first one, unless the server chose
/// another of them. An enum's own type has an id that only its database knows, so a label also takes each type that is not
/// built in. Another type with a name has none here, because the server says its id (`named_type.zig`).
pub fn type_ids(comptime Scalar: type) []const TypeId {
    return switch (comptime kind_of(Scalar).?) {
        .text => &.{ .text, .varchar, .bpchar, .name },
        .label => &.{ .text, .varchar, .bpchar, .name, .first_made },
        .composite, .own => &.{},
        .inet => &.{ .inet, .cidr },
        .range => &.{@field(TypeId, range.type_name(Scalar).?)},
        inline else => |kind| &.{@field(TypeId, @tagName(kind))},
    };
}

/// The types of an array of `Scalar`, in the order of `type_ids`.
pub fn array_type_ids(comptime Scalar: type) []const TypeId {
    return switch (comptime kind_of(Scalar).?) {
        .text => &.{ .text_array, .varchar_array, .bpchar_array, .name_array },
        .label => &.{ .text_array, .varchar_array, .bpchar_array, .name_array, .first_made },
        .composite, .own => &.{},
        .inet => &.{ .inet_array, .cidr_array },
        .range => &.{@field(TypeId, range.type_name(Scalar).? ++ "_array")},
        inline else => |kind| &.{@field(TypeId, @tagName(kind) ++ "_array")},
    };
}

/// The bytes of each value of the type, or null when they are not always as many.
pub fn sized_bytes(comptime Scalar: type) ?usize {
    return switch (comptime kind_of(Scalar).?) {
        .bool => @sizeOf(u8),
        .int2, .int4, .int8, .oid, .float4, .float8 => @sizeOf(Scalar),
        .date => @sizeOf(i32),
        .time, .timestamp, .timestamptz => @sizeOf(i64),
        .uuid => constants.uuid_bytes,
        .numeric, .text, .label, .bytea, .interval, .json, .jsonb, .inet, .range, .composite, .record, .own => null,
    };
}

/// The value that `bytes` holds. A text, a `bytea`, a `json` and a `jsonb` are slices of `bytes`.
pub fn read(comptime Scalar: type, bytes: []const u8) ReadError!Scalar {
    return switch (comptime kind_of(Scalar).?) {
        .bool => read_bool(bytes),
        .int2, .int4, .int8, .oid => read_int(Scalar, bytes),
        .float4 => @bitCast(try read_int(u32, bytes)),
        .float8 => @bitCast(try read_int(u64, bytes)),
        .numeric => Numeric.from_postgres(bytes),
        .text => read_text(bytes),
        .label => std.meta.stringToEnum(Scalar, bytes) orelse error.UnknownEnumLabel,
        .bytea => .{ .bytes = bytes },
        .uuid => read_uuid(bytes),
        .date => Date.from_postgres(try read_int(i32, bytes)),
        .time => read_time(bytes),
        .timestamp => LocalTimestamp.from_postgres(try read_int(i64, bytes)),
        .timestamptz => Timestamp.from_postgres(try read_int(i64, bytes)),
        .interval => Interval.parse(bytes),
        .json => .{ .text = try read_text(bytes) },
        .jsonb => read_jsonb(bytes),
        .inet => Inet.parse(bytes),
        .range, .own => Scalar.from_postgres(bytes),
        .composite, .record => composite.read(Scalar, bytes),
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
    if (bytes.len != @sizeOf(Int)) return error.Malformed;
    return std.mem.readInt(Int, bytes[0..@sizeOf(Int)], .big);
}

fn read_text(bytes: []const u8) ReadError![]const u8 {
    return if (is_utf8(bytes)) bytes else error.InvalidUtf8;
}

fn read_time(bytes: []const u8) ReadError!Time {
    const time: Time = .{ .microseconds = try read_int(i64, bytes) };
    return if (time.is_valid()) time else error.Malformed;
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
        .bool => writer.int_value(u8, @intFromBool(scalar)),
        .int2, .int4, .int8, .oid => writer.int_value(Scalar, scalar),
        .float4 => writer.int_value(u32, @bitCast(scalar)),
        .float8 => writer.int_value(u64, @bitCast(scalar)),
        .numeric, .interval, .inet => scalar.write(writer),
        .range, .own, .composite => write_measured(Scalar, writer, &scalar),
        .record => @compileError("trompa: PostgreSQL takes no value of the type record; give its attributes one by one"),
        .text => write_text(writer, scalar),
        .label => write_text(writer, @tagName(scalar)),
        .bytea => writer.value(scalar.bytes),
        .uuid => writer.value(&scalar.bytes),
        .date => writer.int_value(i32, try scalar.to_postgres()),
        .time => if (scalar.is_valid()) writer.int_value(i64, scalar.microseconds) else error.TimeOutOfRange,
        .timestamp, .timestamptz => writer.int_value(i64, try scalar.to_postgres()),
        .json => write_text(writer, scalar.text),
        .jsonb => write_jsonb(writer, scalar.text),
    };
}

/// Writes a value whose length is known only at its end.
fn write_measured(comptime Scalar: type, writer: *core.Writer, scalar: *const Scalar) WriteError!void {
    const start = writer.index;
    errdefer writer.index = start;
    const value_start = try writer.start_value();
    if (comptime kind_of(Scalar).? == .composite) try composite.write(Scalar, writer, scalar) else try scalar.to_postgres(writer);
    try writer.end_value(value_start);
}

fn write_text(writer: *core.Writer, text: []const u8) WriteError!void {
    if (!is_utf8(text)) return error.InvalidUtf8;
    try writer.value(text);
}

fn write_jsonb(writer: *core.Writer, text: []const u8) WriteError!void {
    if (!is_utf8(text)) return error.InvalidUtf8;
    const start = writer.index;
    errdefer writer.index = start;
    const value_start = try writer.start_value();
    try writer.int(u8, constants.jsonb_version);
    try writer.put(text);
    try writer.end_value(value_start);
}

/// RFC 3629. It uses the vectors that each CPU of the target has. The wider ones need the program's CPU
/// features, and they matter for long texts alone.
inline fn is_utf8(text: []const u8) bool {
    return is_short_ascii(text) or utf8.is_valid(text, .{});
}

/// Whether a text of 4 to 32 bytes is ASCII. Most texts of a row are, and then two reads that overlap see each byte. False
/// says nothing of a text of another length.
inline fn is_short_ascii(text: []const u8) bool {
    return is_ascii_in_two(u128, text) or is_ascii_in_two(u64, text) or is_ascii_in_two(u32, text);
}

/// Whether a text is one or two words of the type long, and ASCII. The first word and the last one see each byte of it.
inline fn is_ascii_in_two(comptime Word: type, text: []const u8) bool {
    const word_bytes = @sizeOf(Word);
    if (text.len < word_bytes or text.len > word_bytes + word_bytes) return false;
    const bytes: [word_bytes]u8 = @splat(ascii_end);
    const first = std.mem.readInt(Word, text[0..word_bytes], .little);
    const last = std.mem.readInt(Word, text[text.len - word_bytes ..][0..word_bytes], .little);
    return (first | last) & @as(Word, @bitCast(bytes)) == 0;
}

/// The first byte that is not ASCII.
const ascii_end: u8 = 0x80;

// Tests. The bytes come from the `_send` functions of PostgreSQL 16 and 18, such as `int8send`.

const testing = std.testing;
const longest_bytes: usize = 64;
/// Longer than the texts that `is_short_ascii` knows.
const longest_text_bytes: usize = 40;

/// The value writes as `bytes` after their length, reads back from them, and writes nothing where the
/// buffer is one byte too small.
fn expect_bytes(comptime Scalar: type, scalar: Scalar, bytes: []const u8) !void {
    var buffer: [longest_bytes]u8 = undefined;
    const written_bytes = @sizeOf(i32) + bytes.len;
    var writer = core.Writer.init(buffer[0..written_bytes]);
    try write(Scalar, &writer, scalar);
    var reader = core.Reader.init(writer.written());
    try testing.expectEqualSlices(u8, bytes, (try reader.value()).?);
    try testing.expectEqualDeep(scalar, try read(Scalar, bytes));
    for (0..written_bytes) |size| {
        var short = core.Writer.init(buffer[0..size]);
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
    try expect_bytes(i32, -1, "\xff\xff\xff\xff");
    try expect_bytes(u32, 4_294_967_295, "\xff\xff\xff\xff");
    try expect_bytes(f32, -1.5, "\xbf\xc0\x00\x00");
    try expect_bytes(f64, -1.5, "\xbf\xf8\x00\x00\x00\x00\x00\x00");
    try expect_bytes(Numeric, .{ .coefficient = -15, .scale = 1 }, "\x00\x02\x00\x00\x40\x00\x00\x01\x00\x01\x13\x88");
    try expect_bytes(Timestamp, .{ .unix_microseconds = 0 }, "\xff\xfc\xa2\xfe\xc4\xc8\x20\x00");
    try expect_bytes(Timestamp, .infinity, "\x7f\xff\xff\xff\xff\xff\xff\xff");
    try expect_bytes(Timestamp, .negative_infinity, "\x80\x00\x00\x00\x00\x00\x00\x00");
}

test "each date, time and interval has the bytes that PostgreSQL gives it" {
    try expect_bytes(Date, try .from_calendar(2026, 12, 23), "\x00\x00\x26\x7d");
    try expect_bytes(Date, .infinity, "\x7f\xff\xff\xff");
    try expect_bytes(Time, try .from_clock(23, 59, 59, 999_999), "\x00\x00\x00\x14\x1d\xd7\x5f\xff");
    try expect_bytes(LocalTimestamp, .{ .microseconds = 1_798_003_865_000_001 }, "\x00\x03\x06\x45\x2a\x75\xb8\x41");
    // 1 year 2 mons 3 days 04:05:06.000007, and -1 mons +1 day -00:00:01.
    try expect_bytes(Interval, .{ .months = 14, .days = 3, .microseconds = 14_706_000_007 }, "\x00\x00\x00\x03\x6c\x8b\xc0\x87\x00\x00\x00\x03\x00\x00\x00\x0e");
    try expect_bytes(Interval, .{ .months = -1, .days = 1, .microseconds = -1_000_000 }, "\xff\xff\xff\xff\xff\xf0\xbd\xc0\x00\x00\x00\x01\xff\xff\xff\xff");
    try expect_bytes(Interval, .infinity, "\x7f\xff\xff\xff\xff\xff\xff\xff\x7f\xff\xff\xff\x7f\xff\xff\xff");
    try expect_bytes(Interval, .negative_infinity, "\x80\x00\x00\x00\x00\x00\x00\x00\x80\x00\x00\x00\x80\x00\x00\x00");
}

const Mood = enum { sad, ok, @"very happy" };

test "a label is the name of its field, and another name is refused" {
    try expect_bytes(Mood, .@"very happy", "very happy");
    try expect_bytes(Mood, .sad, "sad");
    for ([_][]const u8{ "", "Sad", "sad ", "\xff" }) |name| try testing.expectError(error.UnknownEnumLabel, read(Mood, name));
}

test "a time out of its day is refused in both directions" {
    var writer = core.Writer.init(&.{});
    for ([_]i64{ -1, 86_400_000_001 }) |microseconds| {
        try testing.expectError(error.TimeOutOfRange, write(Time, &writer, .{ .microseconds = microseconds }));
        var bytes: [@sizeOf(i64)]u8 = undefined;
        std.mem.writeInt(i64, &bytes, microseconds, .big);
        try testing.expectError(error.Malformed, read(Time, &bytes));
    }
}

test "the ends of each integer keep their value" {
    inline for (.{ i16, i32, i64, u32 }) |Int| {
        for ([_]Int{ std.math.minInt(Int), 0, 1, std.math.maxInt(Int) }) |number| {
            var bytes: [@sizeOf(Int)]u8 = undefined;
            std.mem.writeInt(Int, &bytes, number, .big);
            try expect_bytes(Int, number, &bytes);
        }
    }
}

test "each type whose values have one size says that size" {
    const moment: Timestamp = .{ .unix_microseconds = 1 };
    const local: LocalTimestamp = .{ .microseconds = 1 };
    const time: Time = .{ .microseconds = 1 };
    const day: Date = try .from_calendar(2026, 12, 23);
    const uuid: Uuid = .{ .bytes = @splat(1) };
    inline for (.{ true, @as(i16, 1), @as(i32, 1), @as(i64, 1), @as(u32, 1), @as(f32, 1), @as(f64, 1), moment, local, time, day, uuid }) |sized| {
        var buffer: [longest_bytes]u8 = undefined;
        var writer = core.Writer.init(&buffer);
        try write(@TypeOf(sized), &writer, sized);
        try testing.expectEqual(sized_bytes(@TypeOf(sized)), writer.index - @sizeOf(i32));
    }
    try testing.expectEqual(null, sized_bytes([]const u8));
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
    try expect_bytes(Inet, .{ .address = .{ .family = .ipv4, .bytes = .{ 192, 168, 1, 5 } ++ .{0} ** 12 }, .prefix_bits = 24 }, "\x02\x18\x00\x04\xc0\xa8\x01\x05");
    try expect_bytes(Json, .{ .text = "{\"a\":  1}" }, "{\"a\":  1}");
    try expect_bytes(Jsonb, .{ .text = "{\"a\": [1, null]}" }, "\x01{\"a\": [1, null]}");
}

test "a range has the bytes that PostgreSQL gives it" {
    try expect_bytes(range.Range(i32), .from(1, 5), "\x02\x00\x00\x00\x04\x00\x00\x00\x01\x00\x00\x00\x04\x00\x00\x00\x05");
    try expect_bytes(range.Range(i64), .empty, "\x01");
}

test "a value of the wrong size or the wrong bytes is malformed" {
    try testing.expectError(error.Malformed, read(bool, "\x02"));
    try testing.expectError(error.Malformed, read(bool, ""));
    try testing.expectError(error.Malformed, read(bool, "\x01\x00"));
    try testing.expectError(error.Malformed, read(i16, "\x00"));
    try testing.expectError(error.Malformed, read(i64, "\x00\x00\x00\x01"));
    try testing.expectError(error.Malformed, read(i32, "\x00\x00\x00\x00\x01"));
    try testing.expectError(error.Malformed, read(f64, "\x00" ** 9));
    try testing.expectError(error.Malformed, read(f32, "\x00" ** 8));
    try testing.expectError(error.Malformed, read(Date, "\x00" ** 8));
    try testing.expectError(error.Malformed, read(Time, "\x00" ** 4));
    try testing.expectError(error.Malformed, read(LocalTimestamp, "\x00" ** 4));
    try testing.expectError(error.Malformed, read(Interval, "\x00" ** 15));
    try testing.expectError(error.Malformed, read(Interval, "\x00" ** 17));
    try testing.expectError(error.Malformed, read(Timestamp, "\x00" ** 7));
    try testing.expectError(error.Malformed, read(Uuid, "\x00" ** 15));
    try testing.expectError(error.Malformed, read(Uuid, "\x00" ** 17));
    try testing.expectError(error.Malformed, read(Jsonb, ""));
    try testing.expectError(error.Malformed, read(Jsonb, "\x02{}"));
    try testing.expectError(error.TimestampOutOfRange, read(Timestamp, "\x7f\xff\xff\x5b\xb3\xb2\x9f\xff"));
}

test "one byte that is not ASCII makes a text no UTF-8, wherever it is" {
    var text: [longest_text_bytes]u8 = @splat('a');
    for (0..text.len + 1) |len| {
        try testing.expectEqualStrings(text[0..len], try read_text(text[0..len]));
        for (0..len) |at| {
            text[at] = ascii_end;
            try testing.expectError(error.InvalidUtf8, read_text(text[0..len]));
            text[at] = 'a';
        }
    }
}

test "a text and a jsonb are UTF-8 in both directions" {
    var buffer: [longest_bytes]u8 = undefined;
    for ([_][]const u8{ "\xc3", "a\xff", "\xed\xa0\x80", "\xc0\x80" }) |text| {
        var writer = core.Writer.init(&buffer);
        try testing.expectError(error.InvalidUtf8, write([]const u8, &writer, text));
        try testing.expectError(error.InvalidUtf8, write(Json, &writer, .{ .text = text }));
        try testing.expectError(error.InvalidUtf8, write(Jsonb, &writer, .{ .text = text }));
        try testing.expectEqual(@as(usize, 0), writer.index);
        try testing.expectError(error.InvalidUtf8, read([]const u8, text));
        try testing.expectError(error.InvalidUtf8, read(Json, text));
    }
    try testing.expectError(error.InvalidUtf8, read(Jsonb, "\x01\"\xff\""));
}
