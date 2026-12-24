//! A statement as a type: its SQL, its parameters and its columns (docs/design.md §4, "Statements").
const std = @import("std");
const core = @import("core");
const field = @import("field.zig");
const limits = @import("limits.zig");
const named_type = @import("named_type.zig");
const scalar = @import("scalar.zig");
const controls_transaction = @import("transaction_control.zig").controls_transaction;
const Field = field.Field;
const NamedType = named_type.NamedType;
const TypeId = @import("type_id.zig").TypeId;

/// A statement without its Zig types, which a connection needs to prepare it and to check it.
pub const Description = struct {
    sql: []const u8,
    parameters: []const Field,
    columns: []const Field,
    /// The types whose ids only the database knows. The server describes `names_sql` to say them.
    named: []const NamedType = &.{},
    names_sql: []const u8 = "",
};

/// A statement whose parameters are the fields of the struct `ParameterStruct`, in the order `$1`, `$2`.
/// Its columns are the fields of `RowStruct`, in the order of the SQL. The names of the fields are for
/// the program alone: nothing compares them with the names in the SQL.
pub fn Statement(comptime sql_text: []const u8, comptime ParameterStruct: type, comptime RowStruct: type) type {
    comptime check_sql(sql_text);
    const named = named_type.names_in(&.{ ParameterStruct, RowStruct });
    const parameter_fields = fields_of(ParameterStruct, "parameter", field.parameter_type_ids, limits.parameters_max, named);
    const column_fields = fields_of(RowStruct, "column", field.column_type_ids, limits.columns_max, named);
    return struct {
        pub const Parameters = ParameterStruct;
        pub const Row = RowStruct;
        pub const description: Description = .{
            .sql = sql_text,
            .parameters = &parameter_fields,
            .columns = &column_fields,
            .named = named,
            .names_sql = named_type.query_of(named),
        };

        /// Writes each parameter in order, as its length and its bytes. A write that fails writes nothing.
        pub fn write_parameters(writer: *core.Writer, parameters: *const Parameters) scalar.WriteError!void {
            const start = writer.index;
            errdefer writer.index = start;
            inline for (@typeInfo(Parameters).@"struct".fields) |parameter| {
                try field.write_parameter(parameter.type, writer, @field(parameters, parameter.name));
            }
        }

        /// The row whose values `values` holds, each as its length and its bytes. The slices of the row are
        /// slices of `values`.
        pub fn read_row(values: []const u8) scalar.ReadError!Row {
            var row: Row = undefined;
            try read_into(values, &row);
            return row;
        }

        /// The same, for a caller that reads many rows: it writes the row where the row is to stay. A result that is a row or an
        /// error is copied once more, and the processor waits for that copy. After an error, `row` is not a row.
        pub inline fn read_into(values: []const u8, row: *Row) scalar.ReadError!void {
            var reader = core.Reader.init(values);
            inline for (@typeInfo(Row).@"struct".fields) |column| {
                @field(row, column.name) = try field.take_column(column.type, &reader);
            }
            try reader.finish();
        }
    };
}

fn check_sql(comptime sql_text: []const u8) void {
    if (sql_text.len == 0) @compileError("trompa: a statement needs SQL");
    @setEvalBranchQuota(std.math.maxInt(u32)); // Each scan has a branch for each byte of the SQL.
    if (core.reader.string_len(sql_text) != null) @compileError("trompa: the SQL of a statement holds a zero byte");
    if (controls_transaction(sql_text)) @compileError("trompa: a statement cannot start or end a transaction; the pool has calls for that");
}

/// The fields of a struct of parameters, of columns or of attributes. It refuses a type that §11 does not list when the
/// program compiles. `named` has the types whose ids only the database knows.
pub fn fields_of(
    comptime Struct: type,
    comptime part: []const u8,
    comptime type_ids: fn (comptime type) ?[]const TypeId,
    comptime count_max: usize,
    comptime named: []const NamedType,
) [struct_fields(Struct, part, count_max).len]Field {
    comptime {
        const members = struct_fields(Struct, part, count_max);
        var fields: [members.len]Field = undefined;
        for (members, &fields) |member, *item| {
            const ids = type_ids(member.type) orelse @compileError("trompa: the " ++ part ++ " '" ++ member.name ++
                "' has the type " ++ @typeName(member.type) ++ ", which docs/design.md §11 does not list");
            const place = place_of(field.sql_name(member.type), named);
            if (place == null and ids.len == 0) @compileError("trompa: the " ++ part ++ " '" ++ member.name ++ "' has the type " ++ field.sql_name(member.type).? ++
                ", whose id only the database knows, and nothing asks for it here");
            item.* = .{ .name = member.name, .type_ids = ids, .named = place };
        }
        return fields;
    }
}

fn place_of(comptime wanted: ?[]const u8, comptime named: []const NamedType) ?u8 {
    const name = wanted orelse return null;
    return for (named, 0..) |*one, place| {
        if (std.mem.eql(u8, one.name, name)) break place;
    } else null;
}

fn struct_fields(comptime Struct: type, comptime part: []const u8, comptime count_max: usize) []const std.builtin.Type.StructField {
    if (@typeInfo(Struct) != .@"struct") @compileError("trompa: a struct has one field for each " ++ part ++ ", and this is none");
    const members = @typeInfo(Struct).@"struct".fields;
    if (members.len > count_max) @compileError("trompa: the struct has more fields than the limit for each " ++ part);
    return members;
}

// Tests.

const testing = std.testing;
const longest_bytes: usize = 128;

const Advance = Statement(
    "UPDATE counters SET value = value + 1 WHERE name = $1 AND value = $2 RETURNING value, note",
    struct { name: []const u8, expected: i64 },
    struct { value: i64, note: ?[]const u8 },
);
const Analyze = Statement("ANALYZE", struct {}, struct {});

test "a statement describes itself without its types" {
    const description = Advance.description;
    try testing.expect(std.mem.startsWith(u8, description.sql, "UPDATE counters"));
    try testing.expectEqual(@as(usize, 2), description.parameters.len);
    try testing.expectEqualStrings("expected", description.parameters[1].name);
    try testing.expect(description.parameters[1].accepts(@intFromEnum(TypeId.int8), &.{}));
    try testing.expect(!description.parameters[1].accepts(@intFromEnum(TypeId.int4), &.{}));
    try testing.expectEqualStrings("note", description.columns[1].name);
    try testing.expect(description.columns[1].accepts(@intFromEnum(TypeId.varchar), &.{}));
    try testing.expectEqual(@as(usize, 0), Analyze.description.parameters.len + Analyze.description.columns.len);
}

test "a statement writes its parameters in order, or none of them" {
    const expected = "\x00\x00\x00\x01a\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07";
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(buffer[0..expected.len]);
    try Advance.write_parameters(&writer, &.{ .name = "a", .expected = 7 });
    try testing.expectEqualSlices(u8, expected, writer.written());
    for (0..expected.len) |size| {
        var short = core.Writer.init(buffer[0..size]);
        try testing.expectError(error.NoSpaceLeft, Advance.write_parameters(&short, &.{ .name = "a", .expected = 7 }));
        try testing.expectEqual(@as(usize, 0), short.index);
    }
    var nothing = core.Writer.init(buffer[0..0]);
    try Analyze.write_parameters(&nothing, &.{});
}

test "a statement reads each column of a row, and no other count of them" {
    const values = "\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x02ab";
    const row = try Advance.read_row(values);
    try testing.expectEqual(@as(i64, 7), row.value);
    try testing.expectEqualStrings("ab", row.note.?);
    try testing.expectEqual(@as(?[]const u8, null), (try Advance.read_row(values[0..12] ++ "\xff\xff\xff\xff")).note);
    try testing.expectError(error.UnexpectedNull, Advance.read_row("\xff\xff\xff\xff" ++ values[12..]));
    for (0..values.len) |end| try testing.expectError(error.Malformed, Advance.read_row(values[0..end]));
    try testing.expectError(error.Malformed, Advance.read_row(values ++ "\xff\xff\xff\xff"));
    _ = try Analyze.read_row("");
    try testing.expectError(error.Malformed, Analyze.read_row("\xff\xff\xff\xff"));
}
