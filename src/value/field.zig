//! One parameter or one column of a statement: a scalar, an array, or either of them when it can be
//! NULL (docs/design.md §11).
const std = @import("std");
const core = @import("core");
const array = @import("array.zig");
const scalar = @import("scalar.zig");
const TypeId = @import("type_id.zig").TypeId;
const ReadError = scalar.ReadError;
const WriteError = scalar.WriteError;

/// What a connection checks a parameter or a column against, once the server has described it.
pub const Field = struct {
    name: []const u8,
    /// The types of PostgreSQL that the Zig type holds. The first one is the usual one.
    type_ids: []const TypeId,

    pub fn accepts(self: *const Field, type_id: u32) bool {
        return @as(TypeId, @enumFromInt(type_id)).is_in(self.type_ids);
    }
};

/// The types of PostgreSQL that a parameter of the Zig type `Type` can have, or null when §11 does not
/// list `Type`. An array holds the id of its elements, and PostgreSQL refuses another one. So an array
/// of texts or of labels goes to a `text[]` alone, and SQL casts it for a `varchar[]` or for an array of an enum.
pub fn parameter_type_ids(comptime Type: type) ?[]const TypeId {
    if (array.is_element(Type)) return scalar.type_ids(NonNull(Type));
    const Element = SliceElement(NonNull(Type)) orelse return null;
    return array.type_ids(Element)[0..1];
}

/// The types of PostgreSQL that a column of the Zig type `Type` can have, or null when §11 does not list
/// `Type`.
pub fn column_type_ids(comptime Type: type) ?[]const TypeId {
    if (array.is_element(Type)) return scalar.type_ids(NonNull(Type));
    const Element = ArrayElement(NonNull(Type)) orelse return null;
    return array.type_ids(Element);
}

/// Writes the length of a parameter, then its bytes. A write that fails writes nothing.
pub fn write_parameter(comptime Type: type, writer: *core.Writer, parameter: Type) WriteError!void {
    if (comptime array.is_element(Type)) return array.write_element(Type, writer, parameter);
    const Element = comptime SliceElement(NonNull(Type)).?;
    const elements = if (@typeInfo(Type) == .optional) parameter orelse return writer.null_value() else parameter;
    return array.write(Element, writer, elements);
}

/// The value of a column, where null is NULL. Its slices are slices of `bytes`.
pub fn read_column(comptime Type: type, bytes: ?[]const u8) ReadError!Type {
    if (comptime array.is_element(Type)) return array.read_element(Type, bytes);
    const present = bytes orelse return if (@typeInfo(Type) == .optional) null else error.UnexpectedNull;
    return try NonNull(Type).parse(present);
}

/// The next column of a row. Most types have one size, and then the length and the bytes of a value are one read.
pub inline fn take_column(comptime Type: type, reader: *core.Reader) ReadError!Type {
    if (comptime sized_bytes(Type)) |count| {
        if (reader.sized_value(count)) |bytes| return read_column(Type, bytes);
    }
    return read_column(Type, try reader.value());
}

fn sized_bytes(comptime Type: type) ?usize {
    return if (array.is_element(Type)) scalar.sized_bytes(NonNull(Type)) else null;
}

fn NonNull(comptime Type: type) type {
    return switch (@typeInfo(Type)) {
        .optional => |optional| optional.child,
        else => Type,
    };
}

/// The element of a slice that a parameter can be, or null.
fn SliceElement(comptime Type: type) ?type {
    const pointer = switch (@typeInfo(Type)) {
        .pointer => |pointer| pointer,
        else => return null,
    };
    const is_slice = pointer.size == .slice and pointer.is_const and pointer.sentinel_ptr == null;
    return if (is_slice and array.is_element(pointer.child)) pointer.child else null;
}

/// The element of an `Array`, or null when `Type` is none.
fn ArrayElement(comptime Type: type) ?type {
    if (@typeInfo(Type) != .@"struct" or !@hasDecl(Type, "Element")) return null;
    if (@TypeOf(Type.Element) != type or !array.is_element(Type.Element)) return null;
    return if (Type == array.Array(Type.Element)) Type.Element else null;
}

// Tests.

const testing = std.testing;
const Inet = @import("inet.zig").Inet;
const longest_bytes: usize = 64;

test "a type has the ids of its parameter and of its column" {
    try testing.expectEqualSlices(TypeId, &.{.int8}, comptime parameter_type_ids(i64).?);
    try testing.expectEqualSlices(TypeId, &.{ .text, .varchar, .bpchar, .name }, comptime parameter_type_ids(?[]const u8).?);
    try testing.expectEqualSlices(TypeId, &.{.text_array}, comptime parameter_type_ids([]const []const u8).?);
    try testing.expectEqualSlices(TypeId, &.{.int8_array}, comptime parameter_type_ids(?[]const ?i64).?);
    try testing.expectEqualSlices(TypeId, &.{ .text_array, .varchar_array, .bpchar_array, .name_array }, comptime column_type_ids(?array.Array(?[]const u8)).?);
    try testing.expectEqualSlices(TypeId, &.{ .inet, .cidr }, comptime column_type_ids(Inet).?);
    try testing.expectEqualSlices(TypeId, &.{ .inet_array, .cidr_array }, comptime column_type_ids(array.Array(Inet)).?);
}

test "a type that is not in the list has no id" {
    const Record = struct { value: i64 };
    const Named = struct {
        pub const Element = i64;
    };
    inline for (.{ u64, i8, f16, void, ??i64, []u8, [*]const u8, [:0]const u8, *const i64, [4]u8, Record, Named }) |Type| {
        try testing.expect(comptime parameter_type_ids(Type) == null);
        try testing.expect(comptime column_type_ids(Type) == null);
    }
    inline for (.{ enum(u8) { a, _ }, ?enum(u8) { _ } }) |Open| {
        try testing.expect(comptime parameter_type_ids(Open) == null);
    }
    inline for (.{ array.Array(i64), []const array.Array(i64), []const []const i64, []i64, []const ??i64 }) |Type| {
        try testing.expect(comptime parameter_type_ids(Type) == null);
    }
    inline for (.{ []const i64, []const []const u8 }) |Type| {
        try testing.expect(comptime column_type_ids(Type) == null);
    }
}

test "a field accepts the ids of its type and no other" {
    const field: Field = .{ .name = "name", .type_ids = comptime column_type_ids([]const u8).? };
    for ([_]u32{ 25, 1043, 1042, 19 }) |type_id| try testing.expect(field.accepts(type_id));
    for ([_]u32{ 0, 17, 1009, 3802, 16385, std.math.maxInt(u32) }) |type_id| try testing.expect(!field.accepts(type_id));
}

test "a field of a label accepts a text and each type that is not built in" {
    const Mood = enum { sad, ok };
    const field: Field = .{ .name = "mood", .type_ids = comptime column_type_ids(?Mood).? };
    const labels: Field = .{ .name = "moods", .type_ids = comptime column_type_ids(array.Array(Mood)).? };
    for ([_]u32{ 25, 1043, 16_384, 24_577 }) |type_id| try testing.expect(field.accepts(type_id));
    for ([_]u32{ 0, 17, 23, 3802, 16_383 }) |type_id| try testing.expect(!field.accepts(type_id));
    for ([_]u32{ 1009, 24_576 }) |type_id| try testing.expect(labels.accepts(type_id));
    try testing.expect(!labels.accepts(25));
    // The bytes of an array hold the id of its elements, and only the database knows that of an enum.
    try testing.expectEqualSlices(TypeId, &.{.text_array}, comptime parameter_type_ids([]const Mood).?);
}

test "a parameter that is NULL writes no bytes, and an empty array is apart from it" {
    const null_bytes = "\xff\xff\xff\xff";
    const empty = "\x00\x00\x00\x0c\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x14";
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try write_parameter(?i64, &writer, null);
    try write_parameter(?[]const i64, &writer, null);
    try write_parameter(?[]const i64, &writer, &.{});
    try write_parameter([]const i64, &writer, &.{});
    try write_parameter(?bool, &writer, true);
    try testing.expectEqualSlices(u8, null_bytes ++ null_bytes ++ empty ++ empty ++ "\x00\x00\x00\x01\x01", writer.written());
}

test "a column that is NULL reads into an optional field alone" {
    const empty = "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x14";
    const Int8Array = array.Array(i64);
    try testing.expectEqual(@as(?i64, null), try read_column(?i64, null));
    try testing.expectEqual(@as(?Int8Array, null), try read_column(?Int8Array, null));
    try testing.expectError(error.UnexpectedNull, read_column(i64, null));
    try testing.expectError(error.UnexpectedNull, read_column(Int8Array, null));
    try testing.expectEqual(@as(u32, 0), (try read_column(?Int8Array, empty)).?.count);
    try testing.expectEqual(@as(u32, 0), (try read_column(Int8Array, empty)).count);
    try testing.expectError(error.Malformed, read_column(?Int8Array, ""));
    try testing.expectEqual(@as(?i16, 7), try read_column(?i16, "\x00\x07"));
}
