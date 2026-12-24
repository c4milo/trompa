//! An array of one dimension (docs/design.md §11), and its binary form: a header, then each element as
//! its length and its bytes (PostgreSQL's source, src/backend/utils/adt/arrayfuncs.c, `array_send`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const scalar = @import("scalar.zig");
const TypeId = @import("type_id.zig").TypeId;
const ReadError = scalar.ReadError;
const WriteError = scalar.WriteError;

/// Whether an array can hold `Type`: a scalar, or an optional one, whose null is NULL.
pub fn is_element(comptime Type: type) bool {
    return scalar.is_scalar(NonNull(Type));
}

fn NonNull(comptime Type: type) type {
    return switch (@typeInfo(Type)) {
        .optional => |optional| optional.child,
        else => Type,
    };
}

/// The types of PostgreSQL for an array of `Element`.
pub fn type_ids(comptime Element: type) []const TypeId {
    return scalar.array_type_ids(NonNull(Element));
}

/// An array that a server sent. `ArrayElement` is a scalar, or an optional one when an element can be
/// NULL. The elements stay in the row, and `iterator` reads them there.
pub fn Array(comptime ArrayElement: type) type {
    comptime assert(is_element(ArrayElement));
    return struct {
        /// Each element, as its length and its bytes.
        elements: []const u8,
        count: u32,

        const Self = @This();
        pub const Element = ArrayElement;

        /// Reads each element once, so a fault is found here and no later read can fail.
        pub fn parse(bytes: []const u8) ReadError!Self {
            const header = try Header.parse(bytes);
            // A type with a name has no id here. The connection has checked the type of the column.
            const element_types = comptime scalar.type_ids(NonNull(Element));
            if (element_types.len > 0 and !header.element_type.is_in(element_types)) return error.Malformed;
            try check_elements(header.elements, header.count);
            return .{ .elements = header.elements, .count = header.count };
        }

        /// Fails unless `elements` holds `count` elements that can be read, and no more. Each element has
        /// four bytes or more, so the bytes bound the loop, whatever the count says. It is a call of its
        /// own for its proof, and `parse` makes it.
        pub fn check_elements(elements: []const u8, count: u32) ReadError!void {
            var reader = core.Reader.init(elements);
            var left = count;
            while (left > 0) : (left -= 1) {
                _ = try take_element(Element, &reader);
            }
            try reader.finish();
        }

        /// The elements in order. The index of the first one in SQL is lost, and it is almost always 1.
        pub fn iterator(self: *const Self) Iterator {
            return .{ .reader = core.Reader.init(self.elements), .left = self.count };
        }

        pub const Iterator = struct {
            reader: core.Reader,
            left: u32,

            /// The next element, or null after the last. With an optional element, a NULL is an element
            /// whose own value is null.
            pub fn next(self: *Iterator) ?Element {
                if (self.left == 0) return null;
                self.left -= 1;
                return take_element(Element, &self.reader) catch unreachable;
            }
        };
    };
}

/// What comes before the elements.
const Header = struct {
    element_type: TypeId,
    count: u32,
    /// The bytes after the header.
    elements: []const u8,

    pub fn parse(bytes: []const u8) ReadError!Header {
        var reader = core.Reader.init(bytes);
        const dimensions = try reader.int(u32);
        const flags = try reader.int(u32);
        if (flags != constants.array_without_null and flags != constants.array_with_null) return error.Malformed;
        const element_type: TypeId = @enumFromInt(try reader.int(u32));
        // An array with no element has no dimension.
        if (dimensions == 0) return .{ .element_type = element_type, .count = 0, .elements = reader.rest() };
        if (dimensions != 1) return error.ArrayHasDimensions;
        const count = try reader.int(u32);
        _ = try reader.int(i32); // The index of the first element.
        return .{ .element_type = element_type, .count = count, .elements = reader.rest() };
    }
};

inline fn take_element(comptime Element: type, reader: *core.Reader) ReadError!Element {
    return read_element(Element, try reader.value());
}

/// One value that can be NULL, where null is NULL. A column that is no array has this form too.
pub fn read_element(comptime Element: type, bytes: ?[]const u8) ReadError!Element {
    if (@typeInfo(Element) == .optional) {
        return try scalar.read(NonNull(Element), bytes orelse return null);
    }
    return scalar.read(Element, bytes orelse return error.UnexpectedNull);
}

pub fn write_element(comptime Element: type, writer: *core.Writer, element: Element) WriteError!void {
    if (@typeInfo(Element) == .optional) {
        return scalar.write(NonNull(Element), writer, element orelse return writer.null_value());
    }
    return scalar.write(Element, writer, element);
}

/// Writes the length of an array, then its bytes. A write that fails writes nothing.
pub fn write(comptime Element: type, writer: *core.Writer, elements: []const Element) WriteError!void {
    if (elements.len > core.limits.value_bytes_max) return error.NoSpaceLeft;
    const start = writer.index;
    errdefer writer.index = start;
    const value_start = try writer.start_value();
    try writer.int(u32, @intFromBool(elements.len > 0));
    const flags = writer.index;
    try writer.int(u32, constants.array_without_null);
    try writer.int(u32, @intFromEnum(comptime TypeId.written_of(scalar.type_ids(NonNull(Element)))));
    if (elements.len > 0) {
        try writer.int(u32, @intCast(elements.len));
        try writer.int(i32, constants.array_first_index);
    }
    for (elements) |element| {
        try write_element(Element, writer, element);
        if (is_null(Element, element)) writer.overwrite_int(u32, flags, constants.array_with_null);
    }
    try writer.end_value(value_start);
}

fn is_null(comptime Element: type, element: Element) bool {
    return @typeInfo(Element) == .optional and element == null;
}

// Tests. The bytes come from `array_send` of PostgreSQL 16.

const testing = std.testing;
const Date = @import("date.zig").Date;
const Inet = @import("inet.zig").Inet;
const Interval = @import("interval.zig").Interval;
const LocalTimestamp = @import("timestamp.zig").LocalTimestamp;
const Numeric = @import("numeric.zig").Numeric;
const range = @import("range.zig");
const Time = @import("time.zig").Time;
const Timestamp = @import("timestamp.zig").Timestamp;
const Uuid = @import("uuid.zig").Uuid;
const longest_bytes: usize = 128;
const pair_count: usize = 2;

const int4_and_null = "\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x17\x00\x00\x00\x03\x00\x00\x00\x01" ++
    "\x00\x00\x00\x04\x00\x00\x00\x01\xff\xff\xff\xff\x00\x00\x00\x04\x00\x00\x00\x03";
const text_and_null = "\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x19\x00\x00\x00\x03\x00\x00\x00\x01" ++
    "\x00\x00\x00\x01a\xff\xff\xff\xff\x00\x00\x00\x00";
const one_varchar = "\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x04\x13\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x01a";
const no_int8 = "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x14";
const int2_from_index_5 = "\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x15\x00\x00\x00\x02\x00\x00\x00\x05" ++
    "\x00\x00\x00\x02\x00\x07\x00\x00\x00\x02\x00\x08";
const int2_square = "\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x15\x00\x00\x00\x02\x00\x00\x00\x01" ++
    "\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x02\x00\x01\x00\x00\x00\x02\x00\x02" ++
    "\x00\x00\x00\x02\x00\x03\x00\x00\x00\x02\x00\x04";

/// The bytes of an array, with another id for the type of its elements.
fn with_element_type(comptime bytes: []const u8, element_type: TypeId) [bytes.len]u8 {
    var changed = bytes[0..bytes.len].*;
    std.mem.writeInt(u32, changed[element_type_index..][0..@sizeOf(TypeId)], @intFromEnum(element_type), .big);
    return changed;
}

/// Where the header has that id, behind the dimensions and the flags.
const element_type_index: usize = @sizeOf(u32) + @sizeOf(u32);

fn expect_elements(comptime Element: type, bytes: []const u8, expected: []const Element) !void {
    const array = try Array(Element).parse(bytes);
    try testing.expectEqual(expected.len, array.count);
    var iterator = array.iterator();
    for (expected) |element| try testing.expectEqualDeep(@as(?Element, element), iterator.next());
    try testing.expectEqual(@as(?Element, null), iterator.next());
    try testing.expectEqual(@as(usize, 0), iterator.reader.rest().len);
}

fn expect_written(comptime Element: type, elements: []const Element, bytes: []const u8) !void {
    var buffer: [longest_bytes]u8 = undefined;
    const written_bytes = @sizeOf(i32) + bytes.len;
    var writer = core.Writer.init(buffer[0..written_bytes]);
    try write(Element, &writer, elements);
    var reader = core.Reader.init(writer.written());
    try testing.expectEqualSlices(u8, bytes, (try reader.value()).?);
    for (0..written_bytes) |size| {
        var short = core.Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, write(Element, &short, elements));
        try testing.expectEqual(@as(usize, 0), short.index);
    }
}

test "an array gives each element in order, with NULL apart from an empty text" {
    try expect_elements(?i32, int4_and_null, &.{ 1, null, 3 });
    try expect_elements(?[]const u8, text_and_null, &.{ "a", null, "" });
    try expect_elements([]const u8, one_varchar, &.{"a"});
    try expect_elements(i64, no_int8, &.{});
    try expect_elements(i16, int2_from_index_5, &.{ 7, 8 });
}

test "an array writes the bytes that PostgreSQL gives it" {
    try expect_written(?i32, &.{ 1, null, 3 }, int4_and_null);
    try expect_written(?[]const u8, &.{ "a", null, "" }, &with_element_type(text_and_null, .first_made));
    try expect_written(i64, &.{}, no_int8);
    try expect_written(?i64, &.{}, no_int8);
}

fn expect_read_back(comptime Element: type, elements: [pair_count]Element) !void {
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try write(Element, &writer, &elements);
    // A server sends the id of the column's own type.
    writer.overwrite_int(u32, @sizeOf(i32) + element_type_index, @intFromEnum(scalar.type_ids(Element)[0]));
    try expect_elements(Element, writer.written()[@sizeOf(i32)..], &elements);
}

const Mood = enum { sad, ok };

test "an array of each type reads back" {
    try expect_read_back(bool, .{ true, false });
    inline for (.{ i16, i32, i64, f32, f64 }) |Number| try expect_read_back(Number, .{ 1, -2 });
    try expect_read_back(u32, .{ 0, 4_294_967_295 });
    try expect_read_back(Numeric, .{ .{ .coefficient = -1990, .scale = 2 }, .nan });
    try expect_read_back([]const u8, .{ "a", "" });
    try expect_read_back(Mood, .{ .ok, .sad });
    try expect_read_back(scalar.Bytes, .{ .{ .bytes = "\xff" }, .{ .bytes = "" } });
    try expect_read_back(Uuid, .{ .{ .bytes = @splat(1) }, .{ .bytes = @splat(2) } });
    try expect_read_back(Date, .{ .{ .unix_days = 1 }, .infinity });
    try expect_read_back(Time, .{ .{ .microseconds = 0 }, .{ .microseconds = 1 } });
    try expect_read_back(LocalTimestamp, .{ .{ .microseconds = 1 }, .infinity });
    try expect_read_back(Timestamp, .{ .{ .unix_microseconds = 1 }, .infinity });
    try expect_read_back(Interval, .{ .{ .months = 1 }, .{ .days = -1 } });
    try expect_read_back(range.Range(i32), .{ .from(1, 5), .empty });
    try expect_read_back(scalar.Json, .{ .{ .text = "1" }, .{ .text = "[]" } });
    try expect_read_back(scalar.Jsonb, .{ .{ .text = "1" }, .{ .text = "[]" } });
    try expect_read_back(Inet, .{ .host(.{ .family = .ipv4, .bytes = @splat(0) }), .host(.{ .family = .ipv6, .bytes = @splat(1) }) });
}

test "an array of labels has the type of an enum that a database made" {
    // `array_send(ARRAY['sad', 'ok']::mood[])`, where the server gave `mood` the id 24,577.
    const labels = "\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x60\x01\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x03sad\x00\x00\x00\x02ok";
    try expect_elements(Mood, labels, &.{ .sad, .ok });
    try testing.expectError(error.Malformed, Array([]const u8).parse(labels));
    try testing.expectError(error.UnknownEnumLabel, Array(enum { sad }).parse(labels));
    // Only the database knows the id of its enum, and it takes each id of a type that is not built in.
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try write(Mood, &writer, &.{ .sad, .ok });
    try testing.expectEqualSlices(u8, &with_element_type(labels, .first_made), writer.written()[@sizeOf(i32)..]);
}

test "an array that this library does not hold is refused by name" {
    try testing.expectError(error.ArrayHasDimensions, Array(i16).parse(int2_square));
    try testing.expectError(error.UnexpectedNull, Array(i32).parse(int4_and_null));
}

test "an array whose elements have another type is malformed, even where their bytes could be read" {
    try testing.expectError(error.Malformed, Array(i32).parse(no_int8));
    try testing.expectError(error.Malformed, Array(scalar.Bytes).parse(one_varchar));
    try testing.expectError(error.Malformed, Array(?i64).parse(int4_and_null));
}

test "a broken array is malformed" {
    for (0..int4_and_null.len) |end| {
        try testing.expectError(error.Malformed, Array(?i32).parse(int4_and_null[0..end]));
    }
    const inputs = [_][]const u8{
        int4_and_null ++ "\x00",
        no_int8 ++ "\x00",
        // The flags are 2.
        "\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00\x00\x17",
        // The count is 4 and then 4,294,967,295, and three elements follow.
        int4_and_null[0..12] ++ "\x00\x00\x00\x04" ++ int4_and_null[16..],
        int4_and_null[0..12] ++ "\xff\xff\xff\xff" ++ int4_and_null[16..],
        // The count is 2.
        int4_and_null[0..12] ++ "\x00\x00\x00\x02" ++ int4_and_null[16..],
        // An element of five bytes.
        int4_and_null[0..20] ++ "\x00\x00\x00\x05" ++ int4_and_null[24..],
    };
    for (inputs) |input| try testing.expectError(error.Malformed, Array(?i32).parse(input));
}

test "a write that fails in an element writes nothing" {
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try testing.expectError(error.InvalidUtf8, write([]const u8, &writer, &.{ "a", "\xff" }));
    try testing.expectEqual(@as(usize, 0), writer.index);
}
