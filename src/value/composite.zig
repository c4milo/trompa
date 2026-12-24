//! A value of a composite type, and its binary form: the count of the attributes, then for each the id of its type, its length
//! and its bytes (PostgreSQL's source, src/backend/utils/adt/rowtypes.c, `record_send`).
const std = @import("std");
const core = @import("core");
const field = @import("field.zig");
const named_type = @import("named_type.zig");
const scalar = @import("scalar.zig");
const TypeId = @import("type_id.zig").TypeId;

pub fn read(comptime Composite: type, bytes: []const u8) scalar.ReadError!Composite {
    const attributes = @typeInfo(Composite).@"struct".fields;
    var reader = core.Reader.init(bytes);
    if (try reader.int(u32) != attributes.len) return error.WrongAttributes;
    var composite: Composite = undefined;
    inline for (attributes) |attribute| {
        const type_id: TypeId = @enumFromInt(try reader.int(u32));
        if (!is_right(Composite, attribute.type, type_id)) return error.WrongAttributes;
        @field(composite, attribute.name) = try field.read_column(attribute.type, try reader.value());
    }
    try reader.finish();
    return composite;
}

/// Whether the attribute can have this type. A connection has checked the attributes of a composite type with a name, but the
/// value has the id of a domain where the server described the type under it. Nothing has checked a `record`.
fn is_right(comptime Composite: type, comptime Attribute: type, type_id: TypeId) bool {
    const ids = comptime field.attribute_type_ids(Attribute).?;
    if (comptime named_type.kind_of(Composite) == .record) return type_id.is_in(ids);
    return ids.len == 0 or type_id.is_in(ids) or type_id.is_made();
}

/// Writes the bytes of the value. After an error, the caller drops what this wrote.
pub fn write(comptime Composite: type, writer: *core.Writer, composite: *const Composite) scalar.WriteError!void {
    const attributes = @typeInfo(Composite).@"struct".fields;
    try writer.int(u32, attributes.len);
    inline for (attributes) |attribute| {
        try writer.int(u32, @intFromEnum(comptime TypeId.written_of(field.attribute_type_ids(attribute.type).?)));
        try field.write_parameter(attribute.type, writer, @field(composite, attribute.name));
    }
}

// Tests. The bytes come from `record_send` of PostgreSQL 18, for these types:
// CREATE DOMAIN email AS text; CREATE TYPE mood AS ENUM ('sad', 'ok');
// CREATE TYPE shop.address AS (street text, zip int4, mail email, feeling mood, tags text[]);

const testing = std.testing;
const array = @import("array.zig");
const longest_bytes: usize = 128;

const Mood = enum {
    sad,
    ok,
    pub const postgres_type = "mood";
};

/// `ROW('a', NULL, 'x@y', 'ok', '{b}')`. The id of the domain is 24,762 and that of the enum 24,756.
const address = "\x00\x00\x00\x05" ++ "\x00\x00\x00\x19\x00\x00\x00\x01a" ++ "\x00\x00\x00\x17\xff\xff\xff\xff" ++
    "\x00\x00\x60\xba\x00\x00\x00\x03x@y" ++ "\x00\x00\x60\xb4\x00\x00\x00\x02ok" ++
    "\x00\x00\x03\xf1\x00\x00\x00\x19\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x19\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x01b";

fn Address(comptime Texts: type, comptime name: []const u8) type {
    return struct {
        street: []const u8,
        zip: ?i32,
        mail: []const u8,
        feeling: Mood,
        tags: Texts,
        pub const postgres_type = name;
    };
}

test "a composite type gives each attribute, NULL and the value of a domain included" {
    const Sent = Address(array.Array([]const u8), "shop.address");
    const sent = try read(Sent, address);
    try testing.expectEqualStrings("a", sent.street);
    try testing.expectEqual(null, sent.zip);
    try testing.expectEqualStrings("x@y", sent.mail);
    try testing.expectEqual(.ok, sent.feeling);
    var tags = sent.tags.iterator();
    try testing.expectEqualStrings("b", tags.next().?);
    for (0..address.len) |end| try testing.expectError(error.Malformed, read(Sent, address[0..end]));
    try testing.expectError(error.Malformed, read(Sent, address ++ "\x00"));
}

test "a composite type writes the bytes that PostgreSQL gives it, but for the ids that only the database knows" {
    const Written = Address([]const []const u8, "shop.address");
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try write(Written, &writer, &.{ .street = "a", .zip = null, .mail = "x@y", .feeling = .ok, .tags = &.{"b"} });
    var expected = address.*;
    // The texts, the labels and the arrays of texts are for more than one type.
    const places = [_]usize{ 4, 21, 32, 42, 58 };
    for (places) |place| std.mem.writeInt(u32, expected[place..][0..@sizeOf(TypeId)], @intFromEnum(TypeId.first_made), .big);
    try testing.expectEqualSlices(u8, &expected, writer.written());
}

const count_of_one = "\x00\x00\x00\x01";
const int4_seven = "\x00\x00\x00\x17\x00\x00\x00\x04\x00\x00\x00\x07";
/// The same bytes, whose type is not built in.
const made_seven = "\x00\x00\x60\xba\x00\x00\x00\x04\x00\x00\x00\x07";

test "a composite value with other attributes than the struct is refused" {
    const One = struct {
        number: i32,
        pub const postgres_type = "one";
    };
    try testing.expectEqual(7, (try read(One, count_of_one ++ int4_seven)).number);
    try testing.expectError(error.WrongAttributes, read(One, "\x00\x00\x00\x02" ++ int4_seven ++ int4_seven));
    try testing.expectError(error.WrongAttributes, read(One, "\x00\x00\x00\x00"));
    // An int8.
    try testing.expectError(error.WrongAttributes, read(One, count_of_one ++ "\x00\x00\x00\x14\x00\x00\x00\x08" ++ "\x00" ** 8));
    try testing.expectError(error.UnexpectedNull, read(One, count_of_one ++ "\x00\x00\x00\x17\xff\xff\xff\xff"));
    try testing.expectError(error.Malformed, read(One, count_of_one ++ "\x00\x00\x00\x17\x00\x00\x00\x02\x00\x07"));
}

test "nothing has checked a record, so each of its types is one that the struct knows" {
    const Record = struct {
        number: i32,
        pub const postgres_type = "record";
    };
    const Named = struct {
        number: i32,
        pub const postgres_type = "one";
    };
    try testing.expectEqual(7, (try read(Record, count_of_one ++ int4_seven)).number);
    try testing.expectError(error.WrongAttributes, read(Record, count_of_one ++ made_seven));
    // The type of an attribute can be a domain, and the connection has checked that the domain is one of int4.
    try testing.expectEqual(7, (try read(Named, count_of_one ++ made_seven)).number);
}
