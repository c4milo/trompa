//! A table whose changes a server sends, as a type (docs/design.md §4, "Logical replication").
const std = @import("std");
const core = @import("core");
const array = @import("array.zig");
const field = @import("field.zig");
const limits = @import("limits.zig");
const scalar = @import("scalar.zig");
const statement = @import("statement.zig");
const Field = field.Field;
const TypeId = @import("type_id.zig").TypeId;

/// A column that can hold a long value. An update that leaves such a value as it was does not send it.
pub fn MaybeUnchanged(comptime T: type) type {
    return union(enum) {
        unchanged,
        value: T,

        /// The type of the value.
        pub const Changed = T;
    };
}

/// A replicated table without its Zig types, which a connection checks against what the server says of the table.
pub const Table = struct {
    schema: []const u8,
    name: []const u8,
    /// Both together, as an error names the table.
    full_name: []const u8,
    key: []const Field,
    row: []const Field,
};

/// The changes of the table `table_name`, such as `shop.items`. A name with no schema is one of `public`. The names of the
/// fields of both structs are those of the columns. `KeyStruct` has the key of the table, and `RowStruct` the columns that
/// the program wants.
pub fn Replicated(comptime table_name: []const u8, comptime KeyStruct: type, comptime RowStruct: type) type {
    const names = comptime split_name(table_name);
    const key_fields = statement.fields_of(KeyStruct, "column of a key", field.column_type_ids, limits.columns_max, &.{});
    const row_fields = statement.fields_of(RowStruct, "column", column_type_ids, limits.columns_max, &.{});
    comptime if (row_fields.len == 0) @compileError("trompa: a replicated table needs a column");
    return struct {
        pub const Key = KeyStruct;
        pub const Row = RowStruct;
        pub const table: Table = .{
            .schema = names.schema,
            .name = names.name,
            .full_name = names.schema ++ "." ++ names.name,
            .key = &key_fields,
            .row = &row_fields,
        };
    };
}

const schema_default = "public";

const Names = struct { schema: []const u8, name: []const u8 };

fn split_name(comptime table_name: []const u8) Names {
    if (core.reader.string_len(table_name) != null) @compileError("trompa: the name of a table holds a zero byte");
    const dot = std.mem.indexOfScalar(u8, table_name, '.');
    const names: Names = if (dot) |at| .{ .schema = table_name[0..at], .name = table_name[at + 1 ..] } else .{ .schema = schema_default, .name = table_name };
    for ([_][]const u8{ names.schema, names.name }) |name| if (name.len == 0 or std.mem.indexOfScalar(u8, name, '.') != null) @compileError("trompa: a table has a name such as `items` or `shop.items`");
    return names;
}

/// The type of the value that a column of `Type` holds.
fn Changed(comptime Type: type) ?type {
    if (@typeInfo(Type) != .@"union" or !@hasDecl(Type, "Changed")) return null;
    if (@TypeOf(Type.Changed) != type) return null;
    return if (Type == MaybeUnchanged(Type.Changed)) Type.Changed else null;
}

fn column_type_ids(comptime Type: type) ?[]const TypeId {
    return field.column_type_ids(Changed(Type) orelse Type);
}

/// What the server sends of one column.
pub const Sent = union(enum) {
    null,
    /// An update left it as it was, and it is long.
    unchanged,
    text: []const u8,
    binary: []const u8,
};

pub const ReadError = scalar.ReadError || error{
    /// The server did not send a long value that the update left as it was. A field of the type `MaybeUnchanged` can say so.
    UnchangedValue,
};

/// The value of a column. Its slices are slices of `sent`.
pub fn read_sent(comptime Type: type, sent: *const Sent) ReadError!Type {
    if (comptime Changed(Type)) |Value| {
        if (sent.* == .unchanged) return .unchanged;
        return .{ .value = try read_sent(Value, sent) };
    }
    return switch (sent.*) {
        .null => field.read_column(Type, null),
        .unchanged => error.UnchangedValue,
        .binary => |bytes| field.read_column(Type, bytes),
        // A type of an extension can have no binary form. A label is the same in both.
        .text => |bytes| if (comptime scalar.is_label(NonNull(Type))) field.read_column(Type, bytes) else error.Malformed,
    };
}

fn NonNull(comptime Type: type) type {
    return switch (@typeInfo(Type)) {
        .optional => |optional| optional.child,
        else => Type,
    };
}

// Tests.

const testing = std.testing;
const Mood = enum { sad, ok };
const Items = Replicated("shop.items", struct { id: i64 }, struct { id: i64, name: MaybeUnchanged(?[]const u8), mood: ?Mood });

test "a table has its two names and the types of its columns" {
    try testing.expectEqualStrings("shop", Items.table.schema);
    try testing.expectEqualStrings("items", Items.table.name);
    try testing.expectEqualStrings("shop.items", Items.table.full_name);
    try testing.expectEqualStrings("public.jobs", Replicated("jobs", struct {}, struct { id: i64 }).table.full_name);
    try testing.expectEqual(@as(usize, 1), Items.table.key.len);
    try testing.expect(Items.table.row[1].accepts(@intFromEnum(TypeId.varchar), &.{}));
    try testing.expect(!Items.table.row[1].accepts(@intFromEnum(TypeId.int8), &.{}));
}

test "a value that did not change is not NULL, and only one type can say it" {
    const Name = MaybeUnchanged(?[]const u8);
    try testing.expectEqual(Name.unchanged, try read_sent(Name, &.unchanged));
    try testing.expectEqual(null, (try read_sent(Name, &.null)).value);
    try testing.expectEqualStrings("a", (try read_sent(Name, &.{ .binary = "a" })).value.?);
    try testing.expectError(error.UnchangedValue, read_sent(?[]const u8, &.unchanged));
    try testing.expectEqual(null, try read_sent(?[]const u8, &.null));
    try testing.expectError(error.UnexpectedNull, read_sent([]const u8, &.null));
}

test "only a label is read from a text" {
    try testing.expectEqual(Mood.ok, (try read_sent(?Mood, &.{ .text = "ok" })).?);
    try testing.expectEqual(Mood.sad, try read_sent(Mood, &.{ .binary = "sad" }));
    // As a binary value, these eight digits would be a number.
    try testing.expectError(error.Malformed, read_sent(i64, &.{ .text = "12345678" }));
}

test "a type that looks like one of them is none" {
    const Other = union(enum) {
        unchanged,
        value: i64,
        pub const Changed = i64;
    };
    try testing.expect(comptime column_type_ids(Other) == null);
    try testing.expect(comptime column_type_ids(MaybeUnchanged(u64)) == null);
    try testing.expect(comptime column_type_ids(MaybeUnchanged(array.Array(i64))) != null);
}
