//! Each range of docs/design.md §11, both ways, against the text that the server has for the same value. `type_checks.zig` has
//! the statements of a pair and the check of each sample.
const std = @import("std");
const trompa = @import("trompa");
const Client = @import("client.zig").Client;
const type_checks = @import("type_checks.zig");
const Range = trompa.Range;
const Multirange = trompa.Multirange;
const check = type_checks.check;

fn RangePair(comptime sql_type: []const u8, comptime Type: type) type {
    return type_checks.Pair(sql_type, Type, Type);
}

const Int4Range = RangePair("int4range", Range(i32));
const Int8Range = RangePair("int8range", Range(i64));
const NumericRange = RangePair("numrange", Range(trompa.Numeric));
const DateRange = RangePair("daterange", Range(trompa.Date));
const TimestampRange = RangePair("tsrange", Range(trompa.LocalTimestamp));
const TimestamptzRange = RangePair("tstzrange", Range(trompa.Timestamp));
const Int4Multirange = RangePair("int4multirange", Multirange(i32));
const Int8Multirange = RangePair("int8multirange", Multirange(i64));
const NumericMultirange = RangePair("nummultirange", Multirange(trompa.Numeric));
const DateMultirange = RangePair("datemultirange", Multirange(trompa.Date));
const TimestampMultirange = RangePair("tsmultirange", Multirange(trompa.LocalTimestamp));
const TimestamptzMultirange = RangePair("tstzmultirange", Multirange(trompa.Timestamp));
const DateRangeArray = type_checks.ArrayPair("daterange", Range(trompa.Date));
const Int8MultirangeArray = type_checks.ArrayPair("int8multirange", Multirange(i64));

pub const pairs = .{
    Int4Range,           Int8Range,             NumericRange,   DateRange,           TimestampRange, TimestamptzRange, Int4Multirange, Int8Multirange, NumericMultirange, DateMultirange,
    TimestampMultirange, TimestamptzMultirange, DateRangeArray, Int8MultirangeArray,
};

const day: trompa.Date = .{ .unix_days = 20_810 };
const noon: trompa.LocalTimestamp = .{ .microseconds = 1_797_940_800_000_000 };
const moment: trompa.Timestamp = .{ .unix_microseconds = 1_797_940_800_000_000 };
const half: trompa.Numeric = .{ .coefficient = 15, .scale = 1 };
const days: Range(trompa.Date) = .from(day, .infinity);

pub fn run(client: *Client) !void {
    try check(client, Int4Range, Range(i32), &.{
        .{ .from(-1, 5), "[-1,5)" },
        .{ .empty, "empty" },
        .{ .{ .between = .{} }, "(,)" },
        .{ .{ .between = .{ .lower = .{ .included = std.math.minInt(i32) } } }, "[-2147483648,)" },
    });
    try check(client, Int8Range, Range(i64), &.{.{ .from(std.math.minInt(i64), std.math.maxInt(i64)), "[-9223372036854775808,9223372036854775807)" }});
    try check(client, NumericRange, Range(trompa.Numeric), &.{
        .{ .{ .between = .{ .lower = .{ .excluded = half }, .upper = .{ .included = .infinity } } }, "(1.5,Infinity]" },
        .{ .{ .between = .{ .upper = .{ .excluded = half } } }, "(,1.5)" },
    });
    try check(client, DateRange, Range(trompa.Date), &.{.{ days, "[2026-12-23,infinity)" }});
    try check(client, TimestampRange, Range(trompa.LocalTimestamp), &.{.{ .{ .between = .{ .upper = .{ .included = noon } } }, "(,\"2026-12-22 12:00:00\"]" }});
    try check(client, TimestamptzRange, Range(trompa.Timestamp), &.{.{ .from(.negative_infinity, moment), "[-infinity,\"2026-12-22 12:00:00+00\")" }});
    try run_multiranges(client);
}

fn run_multiranges(client: *Client) !void {
    try check(client, Int4Multirange, Multirange(i32), &.{ .{ .from(&.{}), "{}" }, .{ .from(&.{ .from(1, 3), .from(5, 7) }), "{[1,3),[5,7)}" } });
    try check(client, Int8Multirange, Multirange(i64), &.{.{ .from(&.{.from(1, 3)}), "{[1,3)}" }});
    try check(client, NumericMultirange, Multirange(trompa.Numeric), &.{.{ .from(&.{.{ .between = .{ .lower = .{ .included = half } } }}), "{[1.5,)}" }});
    try check(client, DateMultirange, Multirange(trompa.Date), &.{.{ .from(&.{days}), "{[2026-12-23,infinity)}" }});
    try check(client, TimestampMultirange, Multirange(trompa.LocalTimestamp), &.{.{ .from(&.{.{ .between = .{} }}), "{(,)}" }});
    try check(client, TimestamptzMultirange, Multirange(trompa.Timestamp), &.{.{ .from(&.{.from(moment, .infinity)}), "{[\"2026-12-22 12:00:00+00\",infinity)}" }});
    try check(client, DateRangeArray, []const ?Range(trompa.Date), &.{.{ &.{ days, null, .empty }, "{\"[2026-12-23,infinity)\",NULL,empty}" }});
    try check(client, Int8MultirangeArray, []const ?Multirange(i64), &.{.{ &.{ .from(&.{}), null }, "{\"{}\",NULL}" }});
}
