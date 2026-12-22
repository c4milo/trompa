//! The ids of PostgreSQL's types. A built-in type has the same id in each version (PostgreSQL's source,
//! src/include/catalog/pg_type.dat, `oid` and `array_type_oid`).
const std = @import("std");

pub const TypeId = enum(u32) {
    /// No type: the server chooses one.
    unspecified = 0,
    bool = 16,
    bytea = 17,
    name = 19,
    int8 = 20,
    int2 = 21,
    int4 = 23,
    text = 25,
    float8 = 701,
    bpchar = 1042,
    varchar = 1043,
    timestamptz = 1184,
    uuid = 2950,
    jsonb = 3802,
    bool_array = 1000,
    bytea_array = 1001,
    name_array = 1003,
    int2_array = 1005,
    int4_array = 1007,
    text_array = 1009,
    bpchar_array = 1014,
    varchar_array = 1015,
    int8_array = 1016,
    float8_array = 1022,
    timestamptz_array = 1185,
    uuid_array = 2951,
    jsonb_array = 3807,
    _,
};

// Tests.

test "each id is the one that the catalog of PostgreSQL holds" {
    // `SELECT typname, oid, typarray FROM pg_type`, from PostgreSQL 16.
    const catalog = .{
        .{ "bool", 16, 1000 },
        .{ "bytea", 17, 1001 },
        .{ "name", 19, 1003 },
        .{ "int8", 20, 1016 },
        .{ "int2", 21, 1005 },
        .{ "int4", 23, 1007 },
        .{ "text", 25, 1009 },
        .{ "float8", 701, 1022 },
        .{ "bpchar", 1042, 1014 },
        .{ "varchar", 1043, 1015 },
        .{ "timestamptz", 1184, 1185 },
        .{ "uuid", 2950, 2951 },
        .{ "jsonb", 3802, 3807 },
    };
    const members_beside_the_catalog = 1;
    try std.testing.expectEqual(members_beside_the_catalog + 2 * catalog.len, @typeInfo(TypeId).@"enum".fields.len);
    inline for (catalog) |row| {
        try std.testing.expectEqual(row[1], @intFromEnum(@field(TypeId, row[0])));
        try std.testing.expectEqual(row[2], @intFromEnum(@field(TypeId, row[0] ++ "_array")));
    }
}
