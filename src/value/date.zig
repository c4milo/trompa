//! A `date`: one day of the calendar, with no time and no time zone.
const std = @import("std");
const calendar = @import("calendar.zig");
const constants = @import("constants.zig");

pub const Date = struct {
    /// Days since 1970-01-01. The largest and the smallest number are `infinity` and `negative_infinity`, and no day.
    unix_days: i32,

    /// PostgreSQL cannot hold the day.
    pub const Error = error{DateOutOfRange};

    /// PostgreSQL's `infinity`, which is later than each day, and `-infinity`, which is earlier.
    pub const infinity: Date = .{ .unix_days = constants.day_infinity };
    pub const negative_infinity: Date = .{ .unix_days = constants.day_negative_infinity };

    /// The month and the day count from 1. The year 0 is 1 BC.
    pub fn from_calendar(year: i32, month: u8, day: u8) (Error || error{InvalidDate})!Date {
        const wanted: calendar.Day = .{ .year = year, .month = month, .day = day };
        if (!wanted.is_valid()) return error.InvalidDate;
        const date: Date = .{ .unix_days = std.math.cast(i32, calendar.unix_days_of(wanted)) orelse return error.DateOutOfRange };
        return if (date.is_finite()) date else error.DateOutOfRange;
    }

    /// The year, the month and the day, or null for the two infinities.
    pub fn to_calendar(self: Date) ?calendar.Day {
        return if (self.is_finite()) calendar.day_of(self.unix_days) else null;
    }

    /// Whether this is a day, and not one of the two infinities.
    pub fn is_finite(self: Date) bool {
        return self.unix_days != constants.day_infinity and self.unix_days != constants.day_negative_infinity;
    }

    /// The day from PostgreSQL's number, which counts from 2000.
    pub fn from_postgres(days: i32) Error!Date {
        if (days == constants.day_infinity) return infinity;
        if (days == constants.day_negative_infinity) return negative_infinity;
        const unix_days = std.math.add(i32, days, constants.postgres_epoch_days) catch return error.DateOutOfRange;
        const date: Date = .{ .unix_days = unix_days };
        return if (date.is_finite()) date else error.DateOutOfRange;
    }

    pub fn to_postgres(self: Date) Error!i32 {
        if (!self.is_finite()) return self.unix_days;
        const days = std.math.sub(i32, self.unix_days, constants.postgres_epoch_days) catch return error.DateOutOfRange;
        return if (days == constants.day_negative_infinity) error.DateOutOfRange else days;
    }

    /// Writes the day as PostgreSQL does, such as `2026-12-23` or `0044-03-15 BC`: `{f}` in a format string.
    pub fn format(self: Date, writer: anytype) @TypeOf(writer.*).Error!void {
        const day = self.to_calendar() orelse return writer.writeAll(if (self.unix_days > 0) "infinity" else "-infinity");
        try day.format(writer);
        if (day.is_before_christ()) try writer.writeAll(" BC");
    }
};

// Tests. The numbers of PostgreSQL come from `date_send` of PostgreSQL 18.

const testing = std.testing;

test "a day counts from 1970, and PostgreSQL's number counts from 2000" {
    const last_of_postgres = 2_145_031_948;
    const pairs = [_][2]i32{
        .{ 0, -10_957 },
        .{ 10_957, 0 },
        .{ 20_810, 9_853 },
        .{ last_of_postgres + 10_957, last_of_postgres },
        .{ std.math.maxInt(i32) - 1, std.math.maxInt(i32) - 1 - 10_957 },
        .{ std.math.minInt(i32) + 10_957 + 1, std.math.minInt(i32) + 1 },
        .{ Date.infinity.unix_days, std.math.maxInt(i32) },
        .{ Date.negative_infinity.unix_days, std.math.minInt(i32) },
    };
    for (pairs) |pair| {
        const date: Date = .{ .unix_days = pair[0] };
        try testing.expectEqual(pair[1], try date.to_postgres());
        try testing.expectEqual(date, try Date.from_postgres(pair[1]));
    }
}

test "a day that only one of the two counts can hold is refused" {
    for ([_]i32{ std.math.maxInt(i32) - 1, std.math.maxInt(i32) - 10_957 }) |number| {
        try testing.expectError(error.DateOutOfRange, Date.from_postgres(number));
    }
    for ([_]i32{ std.math.minInt(i32) + 1, std.math.minInt(i32) + 10_957 }) |number| {
        try testing.expectError(error.DateOutOfRange, (Date{ .unix_days = number }).to_postgres());
    }
}

test "a date comes from a calendar and goes back to it" {
    const date = try Date.from_calendar(2026, 12, 23);
    try testing.expectEqual(@as(i32, 20_810), date.unix_days);
    try testing.expectEqual(calendar.Day{ .year = 2026, .month = 12, .day = 23 }, date.to_calendar().?);
    try testing.expectError(error.InvalidDate, Date.from_calendar(2026, 2, 29));
    try testing.expectError(error.DateOutOfRange, Date.from_calendar(std.math.maxInt(i32), 1, 1));
    try testing.expectError(error.DateOutOfRange, Date.from_calendar(std.math.minInt(i32), 1, 1));
    const last = calendar.day_of(std.math.maxInt(i32));
    try testing.expectError(error.DateOutOfRange, Date.from_calendar(last.year, last.month, last.day));
    try testing.expectEqual(@as(?calendar.Day, null), Date.infinity.to_calendar());
    try testing.expectEqual(@as(?calendar.Day, null), Date.negative_infinity.to_calendar());
}

test "a date is written as PostgreSQL writes it" {
    try testing.expectFmt("2026-12-23", "{f}", .{try Date.from_calendar(2026, 12, 23)});
    try testing.expectFmt("0001-01-01", "{f}", .{try Date.from_calendar(1, 1, 1)});
    try testing.expectFmt("0001-12-31 BC", "{f}", .{try Date.from_calendar(0, 12, 31)});
    try testing.expectFmt("4714-11-24 BC", "{f}", .{try Date.from_calendar(-4713, 11, 24)});
    try testing.expectFmt("5874897-12-31", "{f}", .{try Date.from_calendar(5_874_897, 12, 31)});
    try testing.expectFmt("infinity -infinity", "{f} {f}", .{ Date.infinity, Date.negative_infinity });
}
