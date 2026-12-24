//! A type that a database made, such as a composite type or a type of an extension (docs/design.md §11, "Types that a database
//! made"). Its id is another one in each database, so a Zig type says its name in `postgres_type`. Before a statement
//! runs, the server describes a query with the names, and the answer has the id of each.
const std = @import("std");
const core = @import("core");
const field = @import("field.zig");
const limits = @import("limits.zig");
const scalar = @import("scalar.zig");
const statement = @import("statement.zig");
const Field = field.Field;
const TypeId = @import("type_id.zig").TypeId;

/// A name that a statement needs, as the server is to describe it.
pub const NamedType = struct {
    /// As SQL writes it.
    name: []const u8,
    /// The attributes of a composite type. Another type has none.
    attributes: []const Field = &.{},
    is_composite: bool = false,
};

/// How a Zig type with a name holds a value.
pub const Kind = enum {
    /// An enum, whose fields are the labels.
    label,
    /// A struct with a field for each attribute.
    composite,
    /// The same, for a row that has no type of its own. The server knows no name for it.
    record,
    /// The type reads and writes its own bytes.
    own,
};

const record_name = "record";

/// The name in `postgres_type`, or null for a Zig type without one.
pub fn name_of(comptime Type: type) ?[]const u8 {
    const has_name = switch (@typeInfo(Type)) {
        .@"struct", .@"enum", .@"union" => @hasDecl(Type, "postgres_type"),
        else => false,
    };
    return if (has_name) Type.postgres_type else null;
}

/// Null for a type without a name, and for one that can hold no value.
pub fn kind_of(comptime Type: type) ?Kind {
    const name = name_of(Type) orelse return null;
    if (@hasDecl(Type, "from_postgres") or @hasDecl(Type, "to_postgres")) return .own;
    return switch (@typeInfo(Type)) {
        .@"enum" => |info| if (info.is_exhaustive) .label else null,
        .@"struct" => if (std.mem.eql(u8, name, record_name)) .record else .composite,
        else => null,
    };
}

/// A value of the type `type_name`, as the bytes that PostgreSQL sends and takes for it. A `geometry` of PostGIS has the
/// bytes of its EWKB.
pub fn Binary(comptime type_name: []const u8) type {
    return struct {
        bytes: []const u8,

        const Self = @This();
        pub const postgres_type = type_name;

        pub fn from_postgres(bytes: []const u8) scalar.ReadError!Self {
            return .{ .bytes = bytes };
        }

        pub fn to_postgres(self: *const Self, writer: *core.Writer) scalar.WriteError!void {
            try writer.put(self.bytes);
        }
    };
}

const Found = struct { Type: type, named: NamedType };

/// The names that a statement with these structs needs. The names of a composite type's attributes come before its own.
pub fn names_in(comptime structs: []const type) []const NamedType {
    comptime {
        var found: []const Found = &.{};
        for (structs) |Struct| found = with_fields_of(found, Struct);
        const named = names_of(found);
        var columns: usize = 0;
        for (named) |*one| {
            if (core.reader.string_len(one.name) != null) @compileError("trompa: the name of a type holds a zero byte");
            columns += 1 + one.attributes.len;
        }
        if (named.len > limits.named_types_max) @compileError("trompa: a statement has more types with a name than the limit");
        if (columns > limits.named_columns_max) @compileError("trompa: the composite types of a statement have more attributes than the limit");
        return named;
    }
}

fn names_of(comptime found: []const Found) []const NamedType {
    comptime {
        var named: [found.len]NamedType = undefined;
        for (found, &named) |one, *item| item.* = one.named;
        const names = named;
        return &names;
    }
}

fn with_fields_of(comptime before: []const Found, comptime Struct: type) []const Found {
    comptime {
        var found = before;
        if (@typeInfo(Struct) != .@"struct") return found; // `fields_of` refuses it.
        for (@typeInfo(Struct).@"struct".fields) |member| found = with_type(found, member.type);
        return found;
    }
}

fn with_type(comptime before: []const Found, comptime Type: type) []const Found {
    comptime {
        const Present = field.NonNull(Type);
        const array_of = field.ElementOf(Present);
        var found = if (array_of) |Element| with_type(before, Element) else before;
        const kind = kind_of(field.NonNull(array_of orelse Present)) orelse return found;
        if (array_of == null and (kind == .composite or kind == .record)) found = with_fields_of(found, Present);
        if (kind == .record) return found;
        for (found) |one| if (one.Type == Present) return found;
        const is_composite = kind == .composite and array_of == null;
        return found ++ .{Found{ .Type = Present, .named = .{
            .name = field.sql_name(Present).?,
            .is_composite = is_composite,
            .attributes = if (is_composite) &statement.fields_of(Present, "attribute", field.attribute_type_ids, limits.columns_max, names_of(found)) else &.{},
        } }};
    }
}

/// The query that the server describes. It never runs.
pub fn query_of(comptime named: []const NamedType) []const u8 {
    comptime {
        var sql: []const u8 = "";
        for (named, 0..) |*one, index| {
            sql = sql ++ (if (index == 0) "SELECT " else ", ") ++ "NULL::" ++ one.name;
            if (one.is_composite) sql = sql ++ ", (NULL::" ++ one.name ++ ").*";
        }
        return sql;
    }
}

// Tests.

const testing = std.testing;
const array = @import("array.zig");

const Mood = enum {
    sad,
    ok,
    pub const postgres_type = "mood";
};
const Address = struct {
    street: []const u8,
    feeling: ?Mood,
    pub const postgres_type = "shop.address";
};
const Person = struct {
    name: []const u8,
    homes: array.Array(Address),
    pub const postgres_type = "person";
};
const Pair = struct {
    count: i64,
    name: ?[]const u8,
    pub const postgres_type = "record";
};

fn expect_names(comptime structs: []const type, comptime expected: []const []const u8, comptime sql: []const u8) !void {
    const named = comptime names_in(structs);
    try testing.expectEqual(expected.len, named.len);
    for (expected, named) |name, *one| try testing.expectEqualStrings(name, one.name);
    try testing.expectEqualStrings(sql, comptime query_of(named));
}

test "each type with a name is in the query once, behind the types of its attributes" {
    try expect_names(&.{ struct { a: i64, b: ?[]const []const u8 }, struct {} }, &.{}, "");
    try expect_names(&.{ struct { feeling: Mood }, struct { feeling: ?Mood, other: ?Mood } }, &.{"mood"}, "SELECT NULL::mood");
    try expect_names(&.{ struct { who: Person }, struct {} }, &.{ "mood", "shop.address", "shop.address[]", "person" }, "SELECT NULL::mood" ++
        ", NULL::shop.address, (NULL::shop.address).*, NULL::shop.address[], NULL::person, (NULL::person).*");
    try expect_names(&.{ struct { at: []const ?Binary("geometry") }, struct { pair: Pair, pairs: array.Array(Pair) } }, &.{ "geometry", "geometry[]" }, "SELECT NULL::geometry, NULL::geometry[]");
}

test "a composite type says what each attribute must be" {
    const named = comptime names_in(&.{struct { who: Person }});
    const attributes = named[named.len - 1].attributes;
    try testing.expectEqualStrings("name", attributes[0].name);
    try testing.expect(attributes[0].accepts(@intFromEnum(TypeId.varchar), &.{}));
    // The server gave the third name, `shop.address[]`, the id 7.
    try testing.expect(attributes[1].accepts(7, &.{ 5, 6, 7, 8 }));
    try testing.expect(!attributes[1].accepts(6, &.{ 5, 6, 7, 8 }));
}

test "two structs for one composite type are both checked" {
    const Other = struct {
        street: []const u8,
        feeling: []const u8,
        pub const postgres_type = "shop.address";
    };
    const named = comptime names_in(&.{ struct { a: Address }, struct { b: Other } });
    try testing.expectEqual(3, named.len);
    try testing.expect(named[1].attributes[1].named != null and named[2].attributes[1].named == null);
}

test "a type says how it holds its value" {
    const Open = enum(u8) {
        a,
        _,
        pub const postgres_type = "mood";
    };
    const Choice = union(enum) {
        a,
        pub const postgres_type = "mood";
    };
    try testing.expectEqual(.label, comptime kind_of(Mood).?);
    try testing.expectEqual(.composite, comptime kind_of(Address).?);
    try testing.expectEqual(.record, comptime kind_of(Pair).?);
    try testing.expectEqual(.own, comptime kind_of(Binary("point")).?);
    inline for (.{ i64, []const u8, struct { a: i64 }, enum { a }, Open, Choice }) |Type| {
        try testing.expect(comptime kind_of(Type) == null);
        if (name_of(Type) != null) try testing.expect(comptime field.column_type_ids(Type) == null);
    }
}

test "a type is for a parameter or for a column when each part of it is" {
    const Sent = struct {
        homes: []const Address,
        pub const postgres_type = "sent";
    };
    const ReadOnly = struct {
        pub const postgres_type = "mine";
        pub fn from_postgres(_: []const u8) scalar.ReadError!@This() {
            return .{};
        }
    };
    try testing.expect(comptime field.parameter_type_ids(Sent) != null and field.column_type_ids(Sent) == null);
    try testing.expect(comptime field.parameter_type_ids(Person) == null and field.column_type_ids(Person) != null);
    try testing.expect(comptime field.parameter_type_ids(Pair) == null and field.column_type_ids(?Pair) != null);
    try testing.expect(comptime field.parameter_type_ids([]const ReadOnly) == null and field.column_type_ids(array.Array(ReadOnly)) != null);
}

test "a value of the program's own type keeps each byte" {
    const point: Binary("point") = try .from_postgres("\x00\xff");
    var buffer: [2]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try point.to_postgres(&writer);
    try testing.expectEqualSlices(u8, "\x00\xff", writer.written());
}
