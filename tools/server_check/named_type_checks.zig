//! The types that a database made (docs/design.md §11), both ways, against the text that the server has for the same value.
//! `type_checks.zig` has the statements of a pair and the check of each sample.
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const copy_checks = @import("copy_checks.zig");
const request_checks = @import("request_checks.zig");
const type_checks = @import("type_checks.zig");
const Client = client_module.Client;
const check = type_checks.check;
const testing = std.testing;

pub const checks = [_]request_checks.Check{
    .{ .name = "each kind of type goes both ways", .run = both_ways },
    .{ .name = "a column can have a composite type with arrays, and a row with no type of its own", .run = columns },
    .{ .name = "a load writes such types", .run = load },
    .{ .name = "a type that the program made works on the same connections", .run = make_type },
    .{ .name = "a type with other attributes than the program's is no type of the statement", .run = other_attributes },
    .{ .name = "a type that changed after the check is found in the value", .run = change_type },
};

/// An extension that a server can have.
pub const Extension = enum { hstore, vector };

const types_sql =
    \\CREATE SCHEMA town;
    \\CREATE TYPE opinion AS ENUM ('good', 'so so');
    \\CREATE DOMAIN email AS text CHECK (VALUE LIKE '%@%');
    \\CREATE TYPE town.address AS (street text, zip int4, mail email);
    \\CREATE TYPE town.person AS (name varchar(20), home town.address, opinion opinion, "at" point);
    \\CREATE TABLE visitor (id int8, person town.person, opinion opinion, visits date[]);
;

const Opinion = enum {
    good,
    @"so so",
    pub const postgres_type = "opinion";
};
const Address = struct {
    street: []const u8,
    zip: ?i32,
    mail: ?[]const u8,
    pub const postgres_type = "town.address";
};
/// A type that the program reads and writes itself.
const Point = struct {
    x: f64,
    y: f64,
    pub const postgres_type = "point";

    pub fn from_postgres(bytes: []const u8) trompa.ReadError!Point {
        var reader: trompa.BinaryReader = .init(bytes);
        const point: Point = .{ .x = try reader.float(f64), .y = try reader.float(f64) };
        try reader.finish();
        return point;
    }

    pub fn to_postgres(point: *const Point, writer: *trompa.BinaryWriter) trompa.WriteError!void {
        try writer.float(f64, point.x);
        try writer.float(f64, point.y);
    }
};
const Person = struct {
    name: []const u8,
    home: ?Address,
    opinion: ?Opinion,
    at: ?Point,
    pub const postgres_type = "town.person";
};
const uses: usize = 2;
const day: trompa.Date = .{ .unix_days = 20_810 };
const HardwareAddress = trompa.Binary("macaddr");

fn PairOf(comptime Type: type) type {
    return type_checks.Pair(Type.postgres_type, Type, Type);
}

fn ArrayPairOf(comptime Type: type) type {
    return type_checks.ArrayPair(Type.postgres_type, Type);
}

/// The row type of a table.
const Visitor = struct {
    id: i64,
    person: ?Person,
    opinion: ?Opinion,
    visits: trompa.Array(trompa.Date),
    pub const postgres_type = "visitor";
};
/// `ROW` gives a value whose attributes have no names.
const Row = struct {
    number: i64,
    text: []const u8,
    nothing: ?bool,
    pub const postgres_type = "record";
};
const SelectVisitor = trompa.Statement("SELECT visitor AS value FROM visitor", struct {}, struct { value: Visitor });
const SelectRow = trompa.Statement("SELECT ROW(1::int8, 'a'::text, NULL::bool) AS value", struct {}, struct { value: Row });
const SelectRows = trompa.Statement("SELECT array_agg(ROW(n, 'a'::text, true)) AS value FROM generate_series(1, 2::int8) n", struct {}, struct { value: trompa.Array(Row) });
const HasText = trompa.Statement("SELECT (SELECT string_agg(visitor::text, ' ' ORDER BY id) FROM visitor) = $1 AS value", struct { text: []const u8 }, struct { value: bool });
const LoadVisitors = trompa.Load("visitor", struct { id: i64, person: ?Person, opinion: ?Opinion, visits: []const trompa.Date });

/// A composite type that the database can have with other attributes.
fn Made(comptime name: []const u8) type {
    return struct {
        first: i64,
        second: []const u8,
        pub const postgres_type = name;
    };
}

fn SelectMade(comptime name: []const u8) type {
    return trompa.Statement("SELECT ROW(1, 'a')::" ++ name ++ " AS value", struct {}, struct { value: Made(name) });
}

const SelectLater = SelectMade("made_later");
const SelectChanged = SelectMade("changed");

fn SelectNull(comptime name: []const u8) type {
    return trompa.Statement("SELECT NULL::" ++ name ++ " AS value", struct {}, struct { value: ?Made(name) });
}

const others = .{ SelectNull("renamed"), SelectNull("retyped"), SelectNull("shorter"), SelectNull("longer") };
const others_sql =
    \\CREATE TYPE renamed AS (first int8, "other" text);
    \\CREATE TYPE retyped AS (first int4, second text);
    \\CREATE TYPE shorter AS (first int8);
    \\CREATE TYPE longer AS (first int8, second text, third text);
;

const Distance = trompa.Statement("SELECT $1 <-> '[1,2]'::vector AS value", struct { to: trompa.Vector }, struct { value: f64 });

const pairs = .{
    PairOf(Opinion), PairOf(Address), PairOf(Person), PairOf(Point), PairOf(HardwareAddress), PairOf(trompa.Hstore), PairOf(trompa.Vector), PairOf(trompa.HalfVector),
} ++ .{ ArrayPairOf(Opinion), ArrayPairOf(Address), ArrayPairOf(Point), ArrayPairOf(HardwareAddress), ArrayPairOf(trompa.Hstore), ArrayPairOf(trompa.Vector) };
pub const statements = type_checks.statements_of(pairs) ++ others ++ [_]type{ SelectVisitor, SelectRow, SelectRows, HasText, SelectLater, SelectChanged, Distance };

const home: Address = .{ .street = "Calle 5, \"B\"", .zip = 910_001, .mail = "ada@example.com" };
const home_text = "(\"Calle 5, \"\"B\"\"\",910001,ada@example.com)";
const somewhere: Point = .{ .x = 1.5, .y = -2 };
const ada: Person = .{ .name = "Ada", .home = .{ .street = "a", .zip = 1, .mail = null }, .opinion = null, .at = somewhere };
const card: HardwareAddress = .{ .bytes = "\x08\x00\x2b\x01\x02\x03" };

fn both_ways(client: *Client) !void {
    try client.execute_script(types_sql);
    try check(client, PairOf(Opinion), Opinion, &.{ .{ .good, "good" }, .{ .@"so so", "so so" } });
    try check(client, PairOf(Address), Address, &.{ .{ home, home_text }, .{ .{ .street = "", .zip = null, .mail = null }, "(\"\",,)" } });
    try check(client, PairOf(Point), Point, &.{.{ somewhere, "(1.5,-2)" }});
    try check(client, PairOf(Person), Person, &.{
        .{ .{ .name = "Ada", .home = .{ .street = "a", .zip = 1, .mail = null }, .opinion = .@"so so", .at = somewhere }, "(Ada,\"(a,1,)\",\"so so\",\"(1.5,-2)\")" },
        .{ .{ .name = "", .home = null, .opinion = null, .at = null }, "(\"\",,,)" },
    });
    try check(client, PairOf(HardwareAddress), HardwareAddress, &.{.{ card, "08:00:2b:01:02:03" }});
    try check(client, ArrayPairOf(Opinion), []const ?Opinion, &.{.{ &.{ .@"so so", null }, "{\"so so\",NULL}" }});
    try check(client, ArrayPairOf(Address), []const ?Address, &.{.{ &.{ null, .{ .street = "a", .zip = 1, .mail = null } }, "{NULL,\"(a,1,)\"}" }});
    try check(client, ArrayPairOf(Point), []const ?Point, &.{.{ &.{ somewhere, null }, "{\"(1.5,-2)\",NULL}" }});
    try check(client, ArrayPairOf(HardwareAddress), []const ?HardwareAddress, &.{.{ &.{ card, null }, "{08:00:2b:01:02:03,NULL}" }});
}

/// The only row of a statement. Its slices are valid until the request ends.
fn row_of(client: *Client, comptime S: type, handle: trompa.Handle) !S.Row {
    const event = try client.next();
    const rows = try type_checks.rows_of(event, handle);
    return try rows.next(S) orelse error.NoRow;
}

fn columns(client: *Client) !void {
    try client.execute("INSERT INTO visitor VALUES (7, ROW('Ada', ROW('a', 1, NULL), NULL, '(1.5,-2)'), 'good', '{2026-12-23}')");
    const with_visitor = try client.submit(SelectVisitor, .{});
    const visitor = (try row_of(client, SelectVisitor, with_visitor)).value;
    try testing.expectEqual(7, visitor.id);
    try testing.expectEqualDeep(ada, visitor.person.?);
    try testing.expectEqual(.good, visitor.opinion);
    var visits = visitor.visits.iterator();
    try testing.expectEqual(day, visits.next());
    _ = try client.expect_done(with_visitor, .committed);

    const with_row = try client.submit(SelectRow, .{});
    try testing.expectEqualDeep(Row{ .number = 1, .text = "a", .nothing = null }, (try row_of(client, SelectRow, with_row)).value);
    _ = try client.expect_done(with_row, .committed);
    const with_rows = try client.submit(SelectRows, .{});
    var rows = (try row_of(client, SelectRows, with_rows)).value.iterator();
    try testing.expectEqualDeep(Row{ .number = 1, .text = "a", .nothing = true }, rows.next());
    _ = try client.expect_done(with_rows, .committed);
}

const loaded_rows = [_]LoadVisitors.Row{
    .{ .id = 1, .person = ada, .opinion = .@"so so", .visits = &.{day} },
    .{ .id = 2, .person = null, .opinion = null, .visits = &.{} },
};

fn loaded_row(index: usize) LoadVisitors.Row {
    return loaded_rows[index];
}

fn load(client: *Client) !void {
    try client.execute("DELETE FROM visitor");
    const handle = try client.inner.submit_load(LoadVisitors, .{ .timeout = client_module.request_timeout });
    const done = try client_module.check_done(try copy_checks.load(client, handle, LoadVisitors, loaded_rows.len, loaded_row), .committed);
    try testing.expectEqual(loaded_rows.len, done.rows_affected);
    const text = "(1,\"(Ada,\"\"(a,1,)\"\",,\"\"(1.5,-2)\"\")\",\"so so\",{2026-12-23}) (2,,,{})";
    try testing.expect(try client.read(HasText, .{ .text = text }));
}

fn expect_made(client: *Client, comptime S: type) !void {
    const handle = try client.submit(S, .{});
    const made = (try row_of(client, S, handle)).value;
    try testing.expectEqual(1, made.first);
    try testing.expectEqualStrings("a", made.second);
    _ = try client.expect_done(handle, .committed);
}

/// The statement fails while the type is not there. The same connection asks for it again.
fn make_type(client: *Client) !void {
    _ = try client.expect_server_error(try client.submit(SelectLater, .{}), .undefined_object);
    try client.execute("CREATE TYPE made_later AS (first int8, second text)");
    for (0..uses) |_| try expect_made(client, SelectLater);
}

fn other_attributes(client: *Client) !void {
    try client.execute_script(others_sql);
    inline for (others) |Other| {
        for (0..uses) |_| _ = try client.expect_failure(try client.submit(Other, .{}), .type_mismatch, .not_committed);
    }
}

/// The statement is prepared, so nothing asks for the attributes again.
fn change_type(client: *Client) !void {
    try client.execute("CREATE TYPE changed AS (first int8, second text)");
    try expect_made(client, SelectChanged);
    try client.execute("ALTER TYPE changed ADD ATTRIBUTE third int4");
    const handle = try client.submit(SelectChanged, .{});
    try testing.expectError(error.WrongAttributes, row_of(client, SelectChanged, handle));
    _ = try client.expect_done(handle, .committed);
}

const Entry = trompa.Hstore.Pair;
/// In the order of the server, which has the shorter keys first.
const entries: trompa.Hstore = .from(&[_]Entry{ .{ .key = "none", .value = null }, .{ .key = "a \"b\"", .value = "1" } });
const entries_text = "\"none\"=>NULL, \"a \\\"b\\\"\"=>\"1\"";
const numbers = [_]f32{ 1, -0.5, 3 };
const half_numbers = [_]f16{ 1, -0.5 };

pub fn check_extension(client: *Client, extension: Extension) !void {
    switch (extension) {
        .hstore => {
            try client.execute("CREATE EXTENSION hstore");
            try check(client, PairOf(trompa.Hstore), trompa.Hstore, &.{ .{ entries, entries_text }, .{ .from(&.{}), "" } });
            try check(client, ArrayPairOf(trompa.Hstore), []const ?trompa.Hstore, &.{.{ &.{ .from(&.{.{ .key = "a", .value = "1" }}), null }, "{\"\\\"a\\\"=>\\\"1\\\"\",NULL}" }});
        },
        .vector => {
            try client.execute("CREATE EXTENSION vector");
            try check(client, PairOf(trompa.Vector), trompa.Vector, &.{.{ .from(&numbers), "[1,-0.5,3]" }});
            try check(client, PairOf(trompa.HalfVector), trompa.HalfVector, &.{.{ .from(&half_numbers), "[1,-0.5]" }});
            try check(client, ArrayPairOf(trompa.Vector), []const ?trompa.Vector, &.{.{ &.{ .from(&numbers), null }, "{\"[1,-0.5,3]\",NULL}" }});
            try testing.expectEqual(5, try client.read(Distance, .{ .to = .from(&.{ 4, 6 }) }));
        },
    }
}
