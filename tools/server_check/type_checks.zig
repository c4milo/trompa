//! Each type of docs/design.md §11, both ways, against the text that the server has for the same value. The server
//! reads trompa's binary form and writes its text, and trompa reads the binary form of what the server reads from
//! that text.
const std = @import("std");
const trompa = @import("trompa");
const Client = @import("client.zig").Client;

/// A value of trompa, and the server's text for it.
fn Sample(comptime Type: type) type {
    return struct { Type, []const u8 };
}

/// The two statements of one type. `Received` is what a column has, which differs for an array.
fn Pair(comptime sql_type: []const u8, comptime Type: type, comptime Received: type) type {
    return struct {
        const Sent = trompa.Statement("SELECT ($1::" ++ sql_type ++ ")::text AS value", struct { sent: ?Type }, struct { value: ?[]const u8 });
        const Read = trompa.Statement("SELECT ($1::text)::" ++ sql_type ++ " AS value", struct { text: ?[]const u8 }, struct { value: ?Received });
    };
}

const Bool = Pair("bool", bool, bool);
const Int2 = Pair("int2", i16, i16);
const Int4 = Pair("int4", i32, i32);
const Int8 = Pair("int8", i64, i64);
const Float8 = Pair("float8", f64, f64);
const Text = Pair("text", []const u8, []const u8);
const Bytea = Pair("bytea", trompa.Bytes, trompa.Bytes);
const Uuid = Pair("uuid", trompa.Uuid, trompa.Uuid);
const Timestamptz = Pair("timestamptz", trompa.Timestamp, trompa.Timestamp);
const Jsonb = Pair("jsonb", trompa.Jsonb, trompa.Jsonb);

fn ArrayPair(comptime sql_type: []const u8, comptime Element: type) type {
    return Pair(sql_type ++ "[]", []const ?Element, trompa.Array(?Element));
}

const BoolArray = ArrayPair("bool", bool);
const Int2Array = ArrayPair("int2", i16);
const Int4Array = ArrayPair("int4", i32);
const Int8Array = ArrayPair("int8", i64);
const Float8Array = ArrayPair("float8", f64);
const TextArray = ArrayPair("text", []const u8);
const ByteaArray = ArrayPair("bytea", trompa.Bytes);
const UuidArray = ArrayPair("uuid", trompa.Uuid);
const TimestamptzArray = ArrayPair("timestamptz", trompa.Timestamp);
const JsonbArray = ArrayPair("jsonb", trompa.Jsonb);

const pairs = .{
    Bool,      Int2,      Int4,      Int8,      Float8,      Text,      Bytea,      Uuid,      Timestamptz,      Jsonb,
    BoolArray, Int2Array, Int4Array, Int8Array, Float8Array, TextArray, ByteaArray, UuidArray, TimestamptzArray, JsonbArray,
};

/// The statements for the list of the pool.
pub const statements: [2 * pairs.len]type = blk: {
    var found: [2 * pairs.len]type = undefined;
    for (pairs, 0..) |pair, place| {
        found[2 * place] = pair.Sent;
        found[2 * place + 1] = pair.Read;
    }
    break :blk found;
};

const uuid_text = "01234567-89ab-cdef-fedc-ba9876543210";
const uuid: trompa.Uuid = .{ .bytes = .{ 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10 } };
/// 2026-12-22 21:19:29.000001 in UTC.
const moment: trompa.Timestamp = .{ .unix_microseconds = 1_797_974_369_000_001 };
/// The first moment that PostgreSQL has, and the last one that a `Timestamp` holds.
const first_moment: trompa.Timestamp = .{ .unix_microseconds = -210_866_803_200_000_000 };
const last_moment: trompa.Timestamp = .{ .unix_microseconds = 9_223_372_036_854_775_806 };
const words = "a\u{f1}o \u{1f418} \"quoted\" \\ {,}\n'";

pub fn run(client: *Client) !void {
    try check(client, Bool, bool, &.{ .{ true, "true" }, .{ false, "false" } });
    try check(client, Int2, i16, &.{ .{ 0, "0" }, .{ std.math.minInt(i16), "-32768" }, .{ std.math.maxInt(i16), "32767" } });
    try check(client, Int4, i32, &.{ .{ -1, "-1" }, .{ std.math.minInt(i32), "-2147483648" }, .{ std.math.maxInt(i32), "2147483647" } });
    try check(client, Int8, i64, &.{ .{ 1, "1" }, .{ std.math.minInt(i64), "-9223372036854775808" }, .{ std.math.maxInt(i64), "9223372036854775807" } });
    try check(client, Float8, f64, &.{
        .{ -0.0, "-0" },                    .{ 0.1, "0.1" },                      .{ std.math.floatMax(f64), "1.7976931348623157e+308" }, .{ std.math.floatTrueMin(f64), "5e-324" },
        .{ std.math.inf(f64), "Infinity" }, .{ -std.math.inf(f64), "-Infinity" }, .{ std.math.nan(f64), "NaN" },
    });
    try check(client, Text, []const u8, &.{ .{ "", "" }, .{ words, words } });
    try check(client, Bytea, trompa.Bytes, &.{ .{ .{ .bytes = "" }, "\\x" }, .{ .{ .bytes = "\x00\xff'\\" }, "\\x00ff275c" } });
    try check(client, Uuid, trompa.Uuid, &.{.{ uuid, uuid_text }});
    try check(client, Timestamptz, trompa.Timestamp, &.{
        .{ moment, "2026-12-22 21:19:29.000001+00" },   .{ .{ .unix_microseconds = 0 }, "1970-01-01 00:00:00+00" },
        .{ first_moment, "4714-11-24 00:00:00+00 BC" }, .{ last_moment, "294247-01-10 04:00:54.775806+00" },
        .{ .infinity, "infinity" },                     .{ .negative_infinity, "-infinity" },
    });
    try check(client, Jsonb, trompa.Jsonb, &.{ .{ .{ .text = "null" }, "null" }, .{ .{ .text = "{\"a\": [1, \"\u{f1}\"]}" }, "{\"a\": [1, \"\u{f1}\"]}" } });
    try run_arrays(client);
}

fn run_arrays(client: *Client) !void {
    try check(client, BoolArray, []const ?bool, &.{ .{ &.{}, "{}" }, .{ &.{ true, null, false }, "{t,NULL,f}" } });
    try check(client, Int2Array, []const ?i16, &.{.{ &.{ -1, null, 2 }, "{-1,NULL,2}" }});
    try check(client, Int4Array, []const ?i32, &.{.{ &.{ null, null }, "{NULL,NULL}" }});
    try check(client, Int8Array, []const ?i64, &.{.{ &.{std.math.minInt(i64)}, "{-9223372036854775808}" }});
    try check(client, Float8Array, []const ?f64, &.{.{ &.{ 0.5, null, -2 }, "{0.5,NULL,-2}" }});
    try check(client, TextArray, []const ?[]const u8, &.{.{ &.{ "", "NULL", null, "a,\"b\"\\" }, "{\"\",\"NULL\",NULL,\"a,\\\"b\\\"\\\\\"}" }});
    try check(client, ByteaArray, []const ?trompa.Bytes, &.{.{ &.{ .{ .bytes = "\x01" }, null }, "{\"\\\\x01\",NULL}" }});
    try check(client, UuidArray, []const ?trompa.Uuid, &.{.{ &.{ uuid, null }, "{" ++ uuid_text ++ ",NULL}" }});
    try check(client, TimestamptzArray, []const ?trompa.Timestamp, &.{.{ &.{ .infinity, null, moment }, "{infinity,NULL,\"2026-12-22 21:19:29.000001+00\"}" }});
    try check(client, JsonbArray, []const ?trompa.Jsonb, &.{.{ &.{ .{ .text = "[1, 2]" }, null }, "{\"[1, 2]\",NULL}" }});
}

fn check(client: *Client, comptime Both: type, comptime Type: type, samples: []const Sample(Type)) !void {
    for (samples) |sample| {
        try check_sent(client, Both.Sent, sample[0], sample[1]);
        try check_read(client, Both.Read, Type, sample[0], sample[1]);
    }
    try check_sent(client, Both.Sent, null, null);
    try check_read(client, Both.Read, Type, null, null);
}

/// The server reads the value, and its text is as expected.
fn check_sent(client: *Client, comptime S: type, sent: @FieldType(S.Parameters, "sent"), text: ?[]const u8) !void {
    const handle = try client.submit(S, .{ .sent = sent });
    const event = try client.next();
    const rows = try rows_of(event, handle);
    const row = try rows.next(S) orelse return error.NoRow;
    try std.testing.expectEqualDeep(text, row.value);
    _ = try client.expect_done(handle, .committed);
}

/// trompa reads the value that the server read from the text.
fn check_read(client: *Client, comptime S: type, comptime Type: type, expected: ?Type, text: ?[]const u8) !void {
    const handle = try client.submit(S, .{ .text = text });
    const event = try client.next();
    const rows = try rows_of(event, handle);
    const row = try rows.next(S) orelse return error.NoRow;
    if (expected == null or row.value == null) {
        try std.testing.expect(expected == null and row.value == null);
    } else {
        try expect_value(Type, expected.?, row.value.?);
    }
    _ = try client.expect_done(handle, .committed);
}

fn rows_of(event: trompa.Event, handle: trompa.Handle) !*trompa.Rows {
    if (event.handle != handle) return error.OtherRequest;
    return switch (event.kind) {
        .rows => |rows| rows,
        .done => error.NoRow,
        .failed => |failure| {
            @import("client.zig").print_failure(&failure);
            return error.UnexpectedEnd;
        },
    };
}

fn expect_value(comptime Type: type, expected: Type, found: anytype) !void {
    if (Type == f64) return std.testing.expectEqual(@as(u64, @bitCast(expected)), @as(u64, @bitCast(found)));
    if (@TypeOf(found) == Type) return std.testing.expectEqualDeep(expected, found);
    var elements = found.iterator();
    for (expected) |element| try std.testing.expectEqualDeep(element, elements.next().?);
    try std.testing.expect(elements.next() == null);
}
