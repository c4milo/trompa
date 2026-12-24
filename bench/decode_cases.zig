//! What one row costs a program: `Rows.next`, and the values of the row. There is a case for each type of
//! docs/design.md §11, and `decode-empty` is the row without a column. An array is read to its last element.
const std = @import("std");
const core = @import("core");
const pool = @import("pool");
const value = @import("value");
const wire = @import("wire");
const constants = @import("constants.zig");
const Case = @import("case.zig").Case;
const Program = @import("program.zig").Program;
const Rows = pool.Rows;
/// What a connection gives the pool.
const GivenRows = std.meta.Child(@FieldType(@FieldType(Rows, "internal"), "rows"));

const iterations: u32 = 200_000;
const text = "a name of 24 characters.";
const document =
    \\{"id": 7, "tags": ["a", "b"]}
;

const Mood = enum { sad, calm, glad };

const Empty = value.Statement("SELECT", struct {}, struct {});

pub const all = fixed ++ in_place;

/// The types whose values are copied out of the row.
pub const fixed = [_]Case{
    .{ .name = "decode-empty", .iterations = iterations, .setup = Decode(Empty, .{}).setup, .run = Decode(Empty, .{}).run },
    decode("decode-bool", bool, bool, true),
    decode("decode-int2", i16, i16, 7),
    decode("decode-int4", i32, i32, 7),
    decode("decode-int8", i64, i64, 7),
    decode("decode-oid", u32, u32, 7),
    decode("decode-float4", f32, f32, 7.5),
    decode("decode-float8", f64, f64, 7.5),
    decode("decode-numeric", value.Numeric, value.Numeric, .{ .coefficient = 1_234_567_890, .scale = 2 }),
    decode("decode-uuid", value.Uuid, value.Uuid, .{ .bytes = @splat(7) }),
    decode("decode-date", value.Date, value.Date, .{ .unix_days = 7 }),
    decode("decode-time", value.Time, value.Time, .{ .microseconds = 7 }),
    decode("decode-timestamp", value.LocalTimestamp, value.LocalTimestamp, .{ .microseconds = 7 }),
    decode("decode-timestamptz", value.Timestamp, value.Timestamp, .{ .unix_microseconds = 7 }),
    decode("decode-interval", value.Interval, value.Interval, .{ .months = 7, .days = 7, .microseconds = 7 }),
    decode("decode-inet", value.Inet, value.Inet, .{ .address = .{ .family = .ipv4, .bytes = @splat(7) }, .prefix_bits = 24 }),
};

/// The values that lie in the row while a program reads them, and an enum, whose name lies there.
pub const in_place = [_]Case{
    decode("decode-text", []const u8, []const u8, text),
    decode("decode-enum", Mood, Mood, .calm),
    decode("decode-bytea", value.Bytes, value.Bytes, .{ .bytes = text }),
    decode("decode-json", value.Json, value.Json, .{ .text = document }),
    decode("decode-jsonb", value.Jsonb, value.Jsonb, .{ .text = document }),
    decode("decode-int8-array", []const i64, value.Array(i64), &@as([constants.elements_count]i64, @splat(7))),
    .{ .name = "decode-text-array", .iterations = iterations, .setup = setup_texts, .run = Texts.run },
    .{ .name = "decode-dynamic", .iterations = iterations, .setup = Decode(Pair, pair).setup, .run = run_dynamic },
};

/// The case of a row with one column of the type `Column`. A parameter of the type `Parameter` has the same bytes.
fn decode(comptime name: []const u8, comptime Parameter: type, comptime Column: type, comptime sample: Parameter) Case {
    const calls = Decode(value.Statement("SELECT", struct { column: Parameter }, struct { column: Column }), .{ .column = sample });
    return .{ .name = name, .iterations = iterations, .setup = calls.setup, .run = calls.run };
}

fn Decode(comptime S: type, comptime sample: S.Parameters) type {
    return struct {
        /// Writes the "DataRow" of the sample.
        fn setup(program: *Program) void {
            var writer: core.Writer = .init(&program.row);
            write_row(S, &writer, &sample) catch unreachable;
            program.row_len = writer.index;
        }

        fn run(program: *Program) void {
            var given = rows_of(program, &.{}, S.description.columns.len);
            var rows: Rows = .{ .part = 0, .internal = .{ .statement = &S.description, .rows = &given } };
            const row = (rows.next(S) catch unreachable).?;
            inline for (@typeInfo(S.Row).@"struct".fields) |field| read(@field(row, field.name));
        }
    };
}

fn write_row(comptime S: type, writer: *core.Writer, sample: *const S.Parameters) !void {
    try writer.int(u8, @intFromEnum(wire.Tag.data_row));
    const start = writer.index;
    try writer.int(u32, 0);
    try writer.int(u16, @intCast(S.description.parameters.len));
    try S.write_parameters(writer, sample);
    writer.overwrite_int(u32, start, @intCast(writer.index - start));
}

const Texts = Decode(value.Statement("SELECT", struct { column: []const []const u8 }, struct { column: value.Array([]const u8) }), .{
    .column = &@as([constants.elements_count][]const u8, @splat(text)),
});

/// The parameter fits each type of text, so it does not say which one its elements have. The row of a server does.
fn setup_texts(program: *Program) void {
    Texts.setup(program);
    var writer: core.Writer = .init(&program.row);
    writer.index = program.row_len;
    writer.overwrite_int(u32, constants.element_type_start, @intFromEnum(value.TypeId.text));
}

/// The rows of an event. The optimizer does not know what they hold.
fn rows_of(program: *const Program, column_type_ids: []const u32, column_count: usize) GivenRows {
    std.mem.doNotOptimizeAway(program);
    return .{ .part = 0, .column_type_ids = column_type_ids, .column_count = column_count, .messages = program.row[0..program.row_len] };
}

/// Uses a value, as a program does. The elements of an array are values too.
fn read(column: anytype) void {
    const Column = @TypeOf(column);
    if (@typeInfo(Column) == .@"struct" and @hasDecl(Column, "Element")) {
        var elements = column.iterator();
        for (0..column.count) |_| std.mem.doNotOptimizeAway(elements.next());
    } else {
        std.mem.doNotOptimizeAway(column);
    }
}

const Pair = value.Statement("SELECT", struct { id: i64, name: []const u8 }, struct { id: i64, name: []const u8 });
const pair: Pair.Parameters = .{ .id = 7, .name = text };
const pair_type_ids = [_]u32{ @intFromEnum(value.TypeId.int8), @intFromEnum(value.TypeId.text) };

/// The two columns of a row of SQL that is known only at run time.
fn run_dynamic(program: *Program) void {
    var given = rows_of(program, &pair_type_ids, pair_type_ids.len);
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = null, .rows = &given } };
    if (!rows.advance()) unreachable;
    std.mem.doNotOptimizeAway(rows.get(i64, 0) catch unreachable);
    std.mem.doNotOptimizeAway(rows.get([]const u8, 1) catch unreachable);
}
