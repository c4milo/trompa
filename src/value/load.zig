//! A load as a type: the table that a COPY fills, and the columns that the program gives (docs/design.md §4,
//! "COPY").
const std = @import("std");
const core = @import("core");
const field = @import("field.zig");
const limits = @import("limits.zig");
const named_type = @import("named_type.zig");
const scalar = @import("scalar.zig");
const statement = @import("statement.zig");
const Description = statement.Description;
const TypeId = @import("type_id.zig").TypeId;

/// Fills a table with rows of the struct `RowStruct`. The name of each field is the name of its column. `table` is
/// SQL text, such as `shop.items`.
pub fn Load(comptime table: []const u8, comptime RowStruct: type) type {
    const named = named_type.names_in(&.{RowStruct});
    const column_fields = statement.fields_of(RowStruct, "column", field.parameter_type_ids, limits.columns_max, named);
    comptime check_load(table, column_fields.len);
    const columns = comptime names_of(&column_fields);
    return struct {
        pub const Row = RowStruct;
        pub const sql = "COPY " ++ table ++ " (" ++ columns ++ ") FROM STDIN (FORMAT binary)";
        /// A query with the columns of the load. The server describes it and does not run it, and so says the
        /// types of the columns.
        pub const check: Description = .{
            .sql = "SELECT " ++ columns ++ " FROM " ++ table,
            .parameters = &.{},
            .columns = &column_fields,
            .named = named,
            .names_sql = named_type.query_of(named),
        };

        /// Writes a row in the binary format of COPY: the count of its fields, then each as its length and its
        /// bytes. A write that fails writes nothing.
        pub fn write_row(writer: *core.Writer, row: *const Row) scalar.WriteError!void {
            // The compiler keeps the writer of a call in registers, because no other pointer leads to it.
            var whole = writer.*;
            try whole.int(i16, column_fields.len);
            inline for (@typeInfo(Row).@"struct".fields) |column| {
                try field.write_parameter(column.type, &whole, @field(row, column.name));
            }
            writer.index = whole.index;
        }
    };
}

fn check_load(comptime table: []const u8, comptime column_count: usize) void {
    if (table.len == 0) @compileError("trompa: a load needs the name of a table");
    if (core.reader.string_len(table) != null) @compileError("trompa: the name of a table holds a zero byte");
    if (column_count == 0) @compileError("trompa: a load needs a column");
}

/// The names of the columns as SQL. Each is in quotes, so it can be a word of SQL or have capital letters.
fn names_of(comptime columns: []const field.Field) []const u8 {
    comptime {
        var names: []const u8 = "";
        for (columns, 0..) |*column, index| {
            if (core.reader.string_len(column.name) != null) @compileError("trompa: the name of a column holds a zero byte");
            names = names ++ (if (index == 0) "\"" else ", \"");
            for (column.name) |byte| names = names ++ if (byte == '"') "\"\"" else &[_]u8{byte};
            names = names ++ "\"";
        }
        return names;
    }
}

// Tests.

const testing = std.testing;
const longest_bytes: usize = 64;

const LoadItems = Load("shop.items", struct { id: i64, @"the \"Name\"": ?[]const u8, tags: []const i32 = &.{} });

test "a load writes its own SQL, with each name in quotes" {
    try testing.expectEqualStrings("COPY shop.items (\"id\", \"the \"\"Name\"\"\", \"tags\") FROM STDIN (FORMAT binary)", LoadItems.sql);
    try testing.expectEqualStrings("SELECT \"id\", \"the \"\"Name\"\"\", \"tags\" FROM shop.items", LoadItems.check.sql);
    try testing.expectEqual(@as(usize, 0), LoadItems.check.parameters.len);
}

test "a load takes the columns whose binary form it writes" {
    const columns = LoadItems.check.columns;
    try testing.expectEqual(@as(usize, 3), columns.len);
    try testing.expect(columns[0].accepts(@intFromEnum(TypeId.int8), &.{}));
    // A time is also eight bytes, and it would take the number without an error.
    try testing.expect(!columns[0].accepts(@intFromEnum(TypeId.timestamptz), &.{}));
    try testing.expect(columns[2].accepts(@intFromEnum(TypeId.int4_array), &.{}));
}

test "a row is the count of its fields and each field, or nothing" {
    const expected = "\x00\x03" ++ "\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07" ++ "\xff\xff\xff\xff" ++
        "\x00\x00\x00\x0c\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x17";
    const row: LoadItems.Row = .{ .id = 7, .@"the \"Name\"" = null };
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try LoadItems.write_row(&writer, &row);
    try testing.expectEqualSlices(u8, expected, writer.written());
    for (0..expected.len) |size| {
        var short = core.Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, LoadItems.write_row(&short, &row));
        try testing.expectEqual(@as(usize, 0), short.index);
    }
    writer.index = 0;
    try testing.expectError(error.InvalidUtf8, LoadItems.write_row(&writer, &.{ .id = 7, .@"the \"Name\"" = "\xff" }));
    try testing.expectEqual(@as(usize, 0), writer.index);
}
