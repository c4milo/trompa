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
    oid = 26,
    json = 114,
    cidr = 650,
    float4 = 700,
    float8 = 701,
    inet = 869,
    bpchar = 1042,
    varchar = 1043,
    date = 1082,
    time = 1083,
    timestamp = 1114,
    timestamptz = 1184,
    interval = 1186,
    numeric = 1700,
    uuid = 2950,
    jsonb = 3802,
    json_array = 199,
    cidr_array = 651,
    bool_array = 1000,
    bytea_array = 1001,
    name_array = 1003,
    int2_array = 1005,
    int4_array = 1007,
    text_array = 1009,
    bpchar_array = 1014,
    varchar_array = 1015,
    int8_array = 1016,
    float4_array = 1021,
    float8_array = 1022,
    oid_array = 1028,
    inet_array = 1041,
    timestamp_array = 1115,
    date_array = 1182,
    time_array = 1183,
    timestamptz_array = 1185,
    interval_array = 1187,
    numeric_array = 1231,
    uuid_array = 2951,
    jsonb_array = 3807,
    record = 2249,
    record_array = 2287,
    int4range = 3904,
    int4range_array = 3905,
    numrange = 3906,
    numrange_array = 3907,
    tsrange = 3908,
    tsrange_array = 3909,
    tstzrange = 3910,
    tstzrange_array = 3911,
    daterange = 3912,
    daterange_array = 3913,
    int8range = 3926,
    int8range_array = 3927,
    int4multirange = 4451,
    nummultirange = 4532,
    tsmultirange = 4533,
    tstzmultirange = 4534,
    datemultirange = 4535,
    int8multirange = 4536,
    int4multirange_array = 6150,
    nummultirange_array = 6151,
    tsmultirange_array = 6152,
    tstzmultirange_array = 6153,
    datemultirange_array = 6155,
    int8multirange_array = 6157,
    /// The first id of a type that is not built in, such as an enum (src/include/access/transam.h,
    /// `FirstNormalObjectId`). In a list of types, it stands for each of those types.
    first_made = 16_384,
    _,

    /// Whether the list holds this type.
    pub fn is_in(self: TypeId, list: []const TypeId) bool {
        if (std.mem.indexOfScalar(TypeId, list, self) != null) return true;
        return self.is_made() and std.mem.indexOfScalar(TypeId, list, .first_made) != null;
    }

    /// Whether the type is not built in.
    pub fn is_made(self: TypeId) bool {
        return @intFromEnum(self) >= @intFromEnum(TypeId.first_made);
    }

    /// The type that the bytes of an array or of a composite type name for a value inside, where `list` has the types that the
    /// value is for. PostgreSQL checks it only when it and the type of the column are both built in (arrayfuncs.c,
    /// `array_recv`, and rowtypes.c, `record_recv`). So where the value is for more than one type, or for one whose id only the
    /// database knows, this is one that is not built in.
    pub fn written_of(list: []const TypeId) TypeId {
        return if (list.len == 1) list[0] else .first_made;
    }
};

// Tests.

test "each id is the one that the catalog of PostgreSQL holds" {
    // `SELECT typname, oid, typarray FROM pg_type`, from PostgreSQL 16 and 18.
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
        .{ "oid", 26, 1028 },
        .{ "json", 114, 199 },
        .{ "cidr", 650, 651 },
        .{ "float4", 700, 1021 },
        .{ "inet", 869, 1041 },
        .{ "date", 1082, 1182 },
        .{ "time", 1083, 1183 },
        .{ "timestamp", 1114, 1115 },
        .{ "interval", 1186, 1187 },
        .{ "numeric", 1700, 1231 },
        .{ "record", 2249, 2287 },
        .{ "int4range", 3904, 3905 },
        .{ "numrange", 3906, 3907 },
        .{ "tsrange", 3908, 3909 },
        .{ "tstzrange", 3910, 3911 },
        .{ "daterange", 3912, 3913 },
        .{ "int8range", 3926, 3927 },
        .{ "int4multirange", 4451, 6150 },
        .{ "nummultirange", 4532, 6151 },
        .{ "tsmultirange", 4533, 6152 },
        .{ "tstzmultirange", 4534, 6153 },
        .{ "datemultirange", 4535, 6155 },
        .{ "int8multirange", 4536, 6157 },
    };
    const members_beside_the_catalog = 2;
    try std.testing.expectEqual(members_beside_the_catalog + 2 * catalog.len, @typeInfo(TypeId).@"enum".fields.len);
    inline for (catalog) |row| {
        try std.testing.expectEqual(row[1], @intFromEnum(@field(TypeId, row[0])));
        try std.testing.expectEqual(row[2], @intFromEnum(@field(TypeId, row[0] ++ "_array")));
    }
}

test "a list with the first made type holds each made type, and no other list does" {
    const made: TypeId = @enumFromInt(24_577);
    try std.testing.expect(made.is_in(&.{ .text, .first_made }));
    try std.testing.expect(TypeId.first_made.is_in(&.{.first_made}));
    try std.testing.expect(!made.is_in(&.{ .text, .varchar }));
    try std.testing.expect(!TypeId.jsonb.is_in(&.{ .text, .first_made }));
}
