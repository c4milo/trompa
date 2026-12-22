//! A parameter whose type is known only when the program runs, for SQL that is no `Statement`
//! (docs/design.md §4, "Statements").
const std = @import("std");
const core = @import("core");
const field = @import("field.zig");
const scalar = @import("scalar.zig");
const Timestamp = @import("timestamp.zig").Timestamp;
const TypeId = @import("type_id.zig").TypeId;
const Uuid = @import("uuid.zig").Uuid;

/// One field for each type of docs/design.md §11, with PostgreSQL's name for it. An array here holds no
/// NULL. SQL can make one of two arrays, or a `Statement` can have it.
pub const Value = union(enum) {
    /// NULL, of the type that the server chooses.
    null,
    bool: bool,
    int2: i16,
    int4: i32,
    int8: i64,
    float8: f64,
    text: []const u8,
    bytea: scalar.Bytes,
    uuid: Uuid,
    timestamptz: Timestamp,
    jsonb: scalar.Jsonb,
    bool_array: []const bool,
    int2_array: []const i16,
    int4_array: []const i32,
    int8_array: []const i64,
    float8_array: []const f64,
    text_array: []const []const u8,
    bytea_array: []const scalar.Bytes,
    uuid_array: []const Uuid,
    timestamptz_array: []const Timestamp,
    jsonb_array: []const scalar.Jsonb,

    /// The type that the statement declares for the parameter.
    pub fn type_id(self: *const Value) TypeId {
        return switch (self.*) {
            .null => .unspecified,
            inline else => |parameter| comptime field.parameter_type_ids(@TypeOf(parameter)).?[0],
        };
    }

    /// Writes the length of the value, then its bytes. A write that fails writes nothing.
    pub fn write(self: *const Value, writer: *core.Writer) scalar.WriteError!void {
        return switch (self.*) {
            .null => writer.null_value(),
            inline else => |parameter| field.write_parameter(@TypeOf(parameter), writer, parameter),
        };
    }
};

// Tests.

const testing = std.testing;
const longest_bytes: usize = 64;

test "each field of a value has the type of its name" {
    inline for (@typeInfo(Value).@"union".fields) |member| {
        const expected: TypeId = if (member.type == void) .unspecified else @field(TypeId, member.name);
        const value: Value = if (member.type == void) .null else @unionInit(Value, member.name, std.mem.zeroes(member.type));
        try testing.expectEqual(expected, value.type_id());
    }
}

test "a value writes what a parameter of its type writes" {
    const values = [_]Value{ .null, .{ .int4 = 7 }, .{ .text = "a" }, .{ .int8_array = &.{} } };
    const expected = "\xff\xff\xff\xff" ++ "\x00\x00\x00\x04\x00\x00\x00\x07" ++ "\x00\x00\x00\x01a" ++
        "\x00\x00\x00\x0c\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x14";
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    for (&values) |*value| try value.write(&writer);
    try testing.expectEqualSlices(u8, expected, writer.written());
}
