//! Statements and loads that must not compile (docs/design.md §4, "Statements"). Each one is a small file that uses
//! `value`, and the build expects the message of its compile error.
const std = @import("std");

const Refused = struct {
    name: []const u8,
    /// What makes the statement or the load.
    statement: []const u8,
    message: []const u8,
};

const all = [_]Refused{
    .{
        .name = "parameter_type",
        .statement = "value.Statement(\"SELECT $1\", struct { size: u64 }, struct {})",
        .message = "trompa: the parameter 'size' has the type u64, which docs/design.md §11 does not list",
    },
    .{
        .name = "parameter_array_that_was_read",
        .statement = "value.Statement(\"SELECT $1\", struct { ids: value.Array(i64) }, struct {})",
        .message = "trompa: the parameter 'ids' has the type array.Array(i64), which docs/design.md §11 does not list",
    },
    .{
        .name = "column_type",
        .statement = "value.Statement(\"SELECT 1\", struct {}, struct { ratio: f16 })",
        .message = "trompa: the column 'ratio' has the type f16, which docs/design.md §11 does not list",
    },
    .{
        .name = "column_slice",
        .statement = "value.Statement(\"SELECT 1\", struct {}, struct { ids: []const i64 })",
        .message = "trompa: the column 'ids' has the type []const i64, which docs/design.md §11 does not list",
    },
    .{
        .name = "no_struct",
        .statement = "value.Statement(\"SELECT $1\", i64, struct {})",
        .message = "trompa: a struct has one field for each parameter, and this is none",
    },
    .{
        .name = "too_many_parameters",
        .statement = "value.Statement(\"SELECT 1\", @Tuple(&@as([value.limits.parameters_max + 1]type, @splat(i64))), struct {})",
        .message = "trompa: the struct has more fields than the limit for each parameter",
    },
    .{
        .name = "too_many_columns",
        .statement = "value.Statement(\"SELECT 1\", struct {}, @Tuple(&@as([value.limits.columns_max + 1]type, @splat(i64))))",
        .message = "trompa: the struct has more fields than the limit for each column",
    },
    .{
        .name = "no_sql",
        .statement = "value.Statement(\"\", struct {}, struct {})",
        .message = "trompa: a statement needs SQL",
    },
    .{
        .name = "zero_byte_in_sql",
        .statement = "value.Statement(\"SELECT 1\\x00\", struct {}, struct {})",
        .message = "trompa: the SQL of a statement holds a zero byte",
    },
    .{
        .name = "transaction_control",
        .statement = "value.Statement(\"commit\", struct {}, struct {})",
        .message = "trompa: a statement cannot start or end a transaction; the pool has calls for that",
    },
    .{
        .name = "load_with_no_table",
        .statement = "value.Load(\"\", struct { id: i64 })",
        .message = "trompa: a load needs the name of a table",
    },
    .{
        .name = "zero_byte_in_table",
        .statement = "value.Load(\"items\\x00\", struct { id: i64 })",
        .message = "trompa: the name of a table holds a zero byte",
    },
    .{
        .name = "load_with_no_column",
        .statement = "value.Load(\"items\", struct {})",
        .message = "trompa: a load needs a column",
    },
    .{
        .name = "load_column_type",
        .statement = "value.Load(\"items\", struct { size: u64 })",
        .message = "trompa: the column 'size' has the type u64, which docs/design.md §11 does not list",
    },
    .{
        .name = "range_of_texts",
        .statement = "value.Statement(\"SELECT $1\", struct { names: value.Range([]const u8) }, struct {})",
        .message = "trompa: PostgreSQL has no range of []const u8; docs/design.md §11 lists the types that a range can have",
    },
    .{
        .name = "record_as_a_parameter",
        .statement = "value.Statement(\"SELECT $1\", struct { row: struct { id: i64, pub const postgres_type = \"record\"; } }, struct {})",
        .message = "which docs/design.md §11 does not list",
    },
    .{
        .name = "attribute_type",
        .statement = "value.Statement(\"SELECT 1\", struct {}, struct { item: struct { size: u64, pub const postgres_type = \"item\"; } })",
        .message = "which docs/design.md §11 does not list",
    },
    .{
        .name = "zero_byte_in_type_name",
        .statement = "value.Statement(\"SELECT 1\", struct {}, struct { mood: value.Binary(\"mood\\x00\") })",
        .message = "trompa: the name of a type holds a zero byte",
    },
    .{
        .name = "too_many_type_names",
        .statement =
        \\ value.Statement("SELECT 1", struct {}, @Tuple(types: {
        \\     var made: [value.limits.named_types_max + 1]type = undefined;
        \\     for (&made, 0..) |*item, index| item.* = value.Binary(&.{'a' + index});
        \\     const types = made;
        \\     break :types &types;
        \\ }))
        ,
        .message = "trompa: a statement has more types with a name than the limit",
    },
    .{
        .name = "replicated_type_name",
        .statement = "value.Replicated(\"items\", struct { id: i64 }, struct { mood: value.Binary(\"mood\") })",
        .message = "trompa: the column 'mood' has the type mood, whose id only the database knows, and nothing asks for it here",
    },
};

/// Adds one compile for each statement to `test_step`. `value` is the module.
pub fn add(b: *std.Build, value: *std.Build.Module, test_step: *std.Build.Step) void {
    const files = b.addWriteFiles();
    for (all) |refused| {
        const source = b.fmt("const value = @import(\"value\");\ncomptime {{\n    _ = {s};\n}}\n", .{refused.statement});
        const object = b.addObject(.{
            .name = refused.name,
            .root_module = b.createModule(.{
                .root_source_file = files.add(b.fmt("{s}.zig", .{refused.name}), source),
                .target = value.resolved_target,
                .optimize = .Debug,
                .imports = &.{.{ .name = "value", .module = value }},
            }),
        });
        object.expect_errors = .{ .contains = refused.message };
        test_step.dependOn(&object.step);
    }
}
