//! Each type of docs/design.md §11, both ways, against the text that the server has for the same value. The server
//! reads trompa's binary form and writes its text, and trompa reads the binary form of what the server reads from
//! that text.
const std = @import("std");
const trompa = @import("trompa");
const Client = @import("client.zig").Client;
const range_checks = @import("range_checks.zig");

/// The longest text of a sample.
const format_bytes_max: usize = 64;

/// A value of trompa, and the server's text for it.
pub fn Sample(comptime Type: type) type {
    return struct { Type, []const u8 };
}

/// The two statements of one type. `Received` is what a column has, which differs for an array.
pub fn Pair(comptime sql_type: []const u8, comptime Type: type, comptime Received: type) type {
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
const Oid = Pair("oid", u32, u32);
const Float4 = Pair("float4", f32, f32);
const Numeric = Pair("numeric", trompa.Numeric, trompa.Numeric);
const Text = Pair("text", []const u8, []const u8);
const Bytea = Pair("bytea", trompa.Bytes, trompa.Bytes);
const Uuid = Pair("uuid", trompa.Uuid, trompa.Uuid);
const Date = Pair("date", trompa.Date, trompa.Date);
const Time = Pair("time", trompa.Time, trompa.Time);
const Timestamp = Pair("timestamp", trompa.LocalTimestamp, trompa.LocalTimestamp);
const Timestamptz = Pair("timestamptz", trompa.Timestamp, trompa.Timestamp);
const Interval = Pair("interval", trompa.Interval, trompa.Interval);
const Inet = Pair("inet", trompa.Inet, trompa.Inet);
const Cidr = Pair("cidr", trompa.Inet, trompa.Inet);
const Json = Pair("json", trompa.Json, trompa.Json);
const Jsonb = Pair("jsonb", trompa.Jsonb, trompa.Jsonb);

/// An enum of the database, and the SQL that makes it.
const Mood = enum { sad, ok, @"very happy" };
const mood_sql = "CREATE TYPE mood AS ENUM ('sad', 'ok', 'very happy')";
const Label = Pair("mood", Mood, Mood);
const LabelArray = ArrayPair("mood", Mood);

pub fn ArrayPair(comptime sql_type: []const u8, comptime Element: type) type {
    return Pair(sql_type ++ "[]", []const ?Element, trompa.Array(?Element));
}

const BoolArray = ArrayPair("bool", bool);
const Int2Array = ArrayPair("int2", i16);
const Int4Array = ArrayPair("int4", i32);
const Int8Array = ArrayPair("int8", i64);
const OidArray = ArrayPair("oid", u32);
const Float4Array = ArrayPair("float4", f32);
const Float8Array = ArrayPair("float8", f64);
const NumericArray = ArrayPair("numeric", trompa.Numeric);
const TextArray = ArrayPair("text", []const u8);
const VarcharArray = ArrayPair("varchar", []const u8);
const CidrArray = ArrayPair("cidr", trompa.Inet);
const ByteaArray = ArrayPair("bytea", trompa.Bytes);
const UuidArray = ArrayPair("uuid", trompa.Uuid);
const DateArray = ArrayPair("date", trompa.Date);
const TimeArray = ArrayPair("time", trompa.Time);
const TimestampArray = ArrayPair("timestamp", trompa.LocalTimestamp);
const TimestamptzArray = ArrayPair("timestamptz", trompa.Timestamp);
const IntervalArray = ArrayPair("interval", trompa.Interval);
const InetArray = ArrayPair("inet", trompa.Inet);
const JsonArray = ArrayPair("json", trompa.Json);
const JsonbArray = ArrayPair("jsonb", trompa.Jsonb);

const scalars = .{ Bool, Int2, Int4, Int8, Oid, Float4, Float8, Numeric, Text, Label, Bytea, Uuid, Date, Time, Timestamp, Timestamptz, Interval, Inet, Cidr, Json, Jsonb };
const arrays = .{ BoolArray, Int2Array, Int4Array, Int8Array, OidArray, Float4Array, Float8Array, NumericArray, TextArray, ByteaArray, UuidArray, DateArray, TimeArray, TimestampArray, TimestamptzArray, IntervalArray, InetArray, JsonArray, JsonbArray, LabelArray, VarcharArray, CidrArray };
const pairs = scalars ++ arrays ++ range_checks.pairs;

pub const statements = statements_of(pairs);

/// The statements of the pairs, for the list of the pool.
pub fn statements_of(comptime tested: anytype) [2 * tested.len]type {
    var found: [2 * tested.len]type = undefined;
    for (tested, 0..) |pair, place| {
        found[2 * place] = pair.Sent;
        found[2 * place + 1] = pair.Read;
    }
    return found;
}

const uuid_text = "01234567-89ab-cdef-fedc-ba9876543210";
const uuid: trompa.Uuid = .{ .bytes = .{ 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10 } };
/// 2026-12-22 21:19:29.000001 in UTC.
const moment: trompa.Timestamp = .{ .unix_microseconds = 1_797_974_369_000_001 };
/// The first moment that PostgreSQL has, and the last one that a `Timestamp` holds.
const first_moment: trompa.Timestamp = .{ .unix_microseconds = -210_866_803_200_000_000 };
const last_moment: trompa.Timestamp = .{ .unix_microseconds = 9_223_372_036_854_775_806 };
const day: trompa.Date = .{ .unix_days = 20_810 };
const later: trompa.LocalTimestamp = .{ .microseconds = 1_797_974_369_000_001 };
const host: trompa.Inet = .host(.{ .family = .ipv4, .bytes = .{ 192, 168, 1, 5 } ++ .{0} ** 12 });
const network: trompa.Inet = .{ .address = .{ .family = .ipv6, .bytes = .{ 0x20, 0x01, 0x0d, 0xb8 } ++ .{0} ** 12 }, .prefix_bits = 32 };
const words = "a\u{f1}o \u{1f418} \"quoted\" \\ {,}\n'";

pub fn run(client: *Client) !void {
    try client.execute(mood_sql);
    try run_numbers(client);
    try run_times(client);
    try run_texts(client);
    try run_arrays(client);
    try run_more_arrays(client);
    try range_checks.run(client);
}

fn run_numbers(client: *Client) !void {
    try check(client, Bool, bool, &.{ .{ true, "true" }, .{ false, "false" } });
    try check(client, Int2, i16, &.{ .{ 0, "0" }, .{ std.math.minInt(i16), "-32768" }, .{ std.math.maxInt(i16), "32767" } });
    try check(client, Int4, i32, &.{ .{ -1, "-1" }, .{ std.math.minInt(i32), "-2147483648" }, .{ std.math.maxInt(i32), "2147483647" } });
    try check(client, Int8, i64, &.{ .{ 1, "1" }, .{ std.math.minInt(i64), "-9223372036854775808" }, .{ std.math.maxInt(i64), "9223372036854775807" } });
    try check(client, Float8, f64, &.{
        .{ -0.0, "-0" },                    .{ 0.1, "0.1" },                      .{ std.math.floatMax(f64), "1.7976931348623157e+308" }, .{ std.math.floatTrueMin(f64), "5e-324" },
        .{ std.math.inf(f64), "Infinity" }, .{ -std.math.inf(f64), "-Infinity" }, .{ std.math.nan(f64), "NaN" },
    });
    try check(client, Oid, u32, &.{ .{ 0, "0" }, .{ std.math.maxInt(u32), "4294967295" } });
    try check(client, Float4, f32, &.{ .{ 0.1, "0.1" }, .{ -1.5, "-1.5" }, .{ std.math.floatMax(f32), "3.4028235e+38" }, .{ std.math.nan(f32), "NaN" } });
    try check(client, Numeric, trompa.Numeric, &.{
        .{ .{ .coefficient = 0, .scale = 0 }, "0" },
        .{ .{ .coefficient = 0, .scale = 3 }, "0.000" },
        .{ .{ .coefficient = -199_000, .scale = 4 }, "-19.9000" },
        .{ .{ .coefficient = 1, .scale = 30 }, "0.000000000000000000000000000001" },
        .{ .{ .coefficient = std.math.maxInt(i128), .scale = 0 }, "170141183460469231731687303715884105727" },
        .{ .{ .coefficient = std.math.minInt(i128), .scale = 7 }, "-17014118346046923173168730371588.4105728" },
        .{ .nan, "NaN" },
        .{ .infinity, "Infinity" },
        .{ .negative_infinity, "-Infinity" },
    });
}

fn run_texts(client: *Client) !void {
    try check(client, Text, []const u8, &.{ .{ "", "" }, .{ words, words } });
    try check(client, Label, Mood, &.{ .{ .sad, "sad" }, .{ .@"very happy", "very happy" } });
    try check(client, Bytea, trompa.Bytes, &.{ .{ .{ .bytes = "" }, "\\x" }, .{ .{ .bytes = "\x00\xff'\\" }, "\\x00ff275c" } });
    try check(client, Uuid, trompa.Uuid, &.{.{ uuid, uuid_text }});
    try check(client, Jsonb, trompa.Jsonb, &.{ .{ .{ .text = "null" }, "null" }, .{ .{ .text = "{\"a\": [1, \"\u{f1}\"]}" }, "{\"a\": [1, \"\u{f1}\"]}" } });
    try check(client, Json, trompa.Json, &.{.{ .{ .text = "{\"a\":  1}" }, "{\"a\":  1}" }});
    try check(client, Inet, trompa.Inet, &.{ .{ host, "192.168.1.5/32" }, .{ network, "2001:db8::/32" } });
    try check(client, Cidr, trompa.Inet, &.{ .{ host, "192.168.1.5/32" }, .{ network, "2001:db8::/32" } });
}

fn run_times(client: *Client) !void {
    try check(client, Date, trompa.Date, &.{
        .{ day, "2026-12-23" },                                             .{ .{ .unix_days = 0 }, "1970-01-01" },
        .{ try trompa.Date.from_calendar(-4713, 11, 24), "4714-11-24 BC" }, .{ try trompa.Date.from_calendar(5_874_897, 12, 31), "5874897-12-31" },
        .{ .infinity, "infinity" },                                         .{ .negative_infinity, "-infinity" },
    });
    try check(client, Time, trompa.Time, &.{ .{ .{ .microseconds = 0 }, "00:00:00" }, .{ try .from_clock(5, 31, 5, 250_000), "05:31:05.25" }, .{ try .from_clock(24, 0, 0, 0), "24:00:00" } });
    try check(client, Timestamp, trompa.LocalTimestamp, &.{ .{ later, "2026-12-22 21:19:29.000001" }, .{ .infinity, "infinity" } });
    try check(client, Timestamptz, trompa.Timestamp, &.{
        .{ moment, "2026-12-22 21:19:29.000001+00" },   .{ .{ .unix_microseconds = 0 }, "1970-01-01 00:00:00+00" },
        .{ first_moment, "4714-11-24 00:00:00+00 BC" }, .{ last_moment, "294247-01-10 04:00:54.775806+00" },
        .{ .infinity, "infinity" },                     .{ .negative_infinity, "-infinity" },
    });
    // PostgreSQL 15 and 16 have no interval without an end, so no sample is one.
    try check(client, Interval, trompa.Interval, &.{
        .{ .{}, "00:00:00" },
        .{ .{ .months = 14, .days = 3, .microseconds = 14_706_000_007 }, "1 year 2 mons 3 days 04:05:06.000007" },
        .{ .{ .months = -1, .days = 1, .microseconds = -1_000_000 }, "-1 mons +1 day -00:00:01" },
    });
}

fn run_more_arrays(client: *Client) !void {
    try check(client, OidArray, []const ?u32, &.{.{ &.{ 0, null, 26 }, "{0,NULL,26}" }});
    try check(client, Float4Array, []const ?f32, &.{.{ &.{ 0.5, null }, "{0.5,NULL}" }});
    try check(client, NumericArray, []const ?trompa.Numeric, &.{.{ &.{ .{ .coefficient = -150, .scale = 2 }, null, .nan }, "{-1.50,NULL,NaN}" }});
    try check(client, DateArray, []const ?trompa.Date, &.{.{ &.{ day, null }, "{2026-12-23,NULL}" }});
    try check(client, TimeArray, []const ?trompa.Time, &.{.{ &.{ .{ .microseconds = 1 }, null }, "{00:00:00.000001,NULL}" }});
    try check(client, TimestampArray, []const ?trompa.LocalTimestamp, &.{.{ &.{ later, null }, "{\"2026-12-22 21:19:29.000001\",NULL}" }});
    try check(client, IntervalArray, []const ?trompa.Interval, &.{.{ &.{ .{ .days = 2 }, null }, "{\"2 days\",NULL}" }});
    try check(client, InetArray, []const ?trompa.Inet, &.{.{ &.{ network, null, host }, "{2001:db8::/32,NULL,192.168.1.5}" }});
    try check(client, JsonArray, []const ?trompa.Json, &.{.{ &.{ .{ .text = "[1]" }, null }, "{[1],NULL}" }});
    try check(client, VarcharArray, []const ?[]const u8, &.{.{ &.{ "a", null }, "{a,NULL}" }});
    try check(client, CidrArray, []const ?trompa.Inet, &.{.{ &.{ network, null }, "{2001:db8::/32,NULL}" }});
    try check(client, LabelArray, []const ?Mood, &.{.{ &.{ .ok, null, .@"very happy" }, "{ok,NULL,\"very happy\"}" }});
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

pub fn check(client: *Client, comptime Both: type, comptime Type: type, samples: []const Sample(Type)) !void {
    for (samples) |sample| {
        try check_sent(client, Both.Sent, sample[0], sample[1]);
        try check_read(client, Both.Read, Type, sample[0], sample[1]);
        if (comptime std.meta.hasMethod(Type, "format")) try check_format(client, Both.Read, Type, sample[0]);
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

/// The server reads the text that trompa writes for a person, and it is the same value.
fn check_format(client: *Client, comptime S: type, comptime Type: type, sample: Type) !void {
    var buffer: [format_bytes_max]u8 = undefined;
    try check_read(client, S, Type, sample, try std.fmt.bufPrint(&buffer, "{f}", .{sample}));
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

pub fn rows_of(event: trompa.Event, handle: trompa.Handle) !*trompa.Rows {
    if (event.handle != handle) return error.OtherRequest;
    return switch (event.kind) {
        .rows => |rows| rows,
        .done, .copy_writable, .copy_data, .listening, .notification, .credential_wanted, .replicating, .slot_made, .change => error.NoRow,
        .failed => |failure| {
            @import("client.zig").print_failure(&failure);
            return error.UnexpectedEnd;
        },
    };
}

fn expect_value(comptime Type: type, expected: Type, found: anytype) !void {
    if (Type == f64) return std.testing.expectEqual(@as(u64, @bitCast(expected)), @as(u64, @bitCast(found)));
    if (Type == f32) return std.testing.expectEqual(@as(u32, @bitCast(expected)), @as(u32, @bitCast(found)));
    if (comptime std.meta.hasMethod(Type, "copy_to")) return expect_numbers(expected, found);
    if (comptime !has_iterator(@TypeOf(found))) return std.testing.expectEqualDeep(expected, found);
    var elements = found.iterator();
    if (@typeInfo(Type) == .pointer) {
        for (expected) |element| try expect_element(element, elements.next().?);
    } else {
        var others = expected.iterator();
        while (others.next()) |element| try std.testing.expectEqualDeep(element, elements.next().?);
    }
    try std.testing.expect(elements.next() == null);
}

/// A vector that was read has its numbers in the row.
fn expect_numbers(expected: anytype, found: @TypeOf(expected)) !void {
    try std.testing.expectEqual(expected.count(), found.count());
    for (0..expected.count()) |index| try std.testing.expectEqual(expected.at(index), found.at(index));
}

/// The element of an array can itself have its own bytes, which are not those of the sample.
fn expect_element(expected: anytype, found: @TypeOf(expected)) !void {
    const Element = @typeInfo(@TypeOf(expected)).optional.child;
    if (comptime !has_iterator(Element) and !std.meta.hasMethod(Element, "copy_to")) return std.testing.expectEqualDeep(expected, found);
    if (expected == null or found == null) return std.testing.expect(expected == null and found == null);
    try expect_value(Element, expected.?, found.?);
}

fn has_iterator(comptime Type: type) bool {
    return std.meta.hasMethod(Type, "iterator");
}
