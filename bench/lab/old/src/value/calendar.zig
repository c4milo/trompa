//! A day of the Gregorian calendar, and its number. PostgreSQL uses that calendar for each year, also for those before
//! people used it (PostgreSQL's source, src/backend/utils/adt/datetime.c, `date2j` and `j2date`).
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

/// The day of a calendar. The year 0 is 1 BC, and the year -1 is 2 BC.
pub const Day = struct {
    year: i32,
    /// 1 to 12.
    month: u8,
    /// 1 to 31.
    day: u8,

    pub fn is_valid(self: Day) bool {
        if (self.month < 1 or self.month > constants.months_per_year) return false;
        return self.day >= 1 and self.day <= days_in_month(self.year, self.month);
    }

    /// Writes the day as PostgreSQL does: `2026-12-23`, and `0044-03-15` for a year before the first one too.
    /// `is_before_christ` says which of the two it is.
    pub fn format(self: Day, writer: anytype) @TypeOf(writer.*).Error!void {
        const year = if (self.is_before_christ()) 1 - @as(i64, self.year) else self.year;
        try writer.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u64, @intCast(year)), self.month, self.day });
    }

    pub fn is_before_christ(self: Day) bool {
        return self.year < 1;
    }
};

fn is_leap(year: i32) bool {
    if (@mod(year, constants.years_per_century) == 0) return @mod(year, constants.years_per_era) == 0;
    return @mod(year, constants.years_per_leap_day) == 0;
}

fn days_in_month(year: i32, month: u8) u8 {
    assert(month >= 1 and month <= constants.months_per_year);
    const is_leap_february = month == constants.february and is_leap(year);
    return constants.days_of_months[month - 1] + @intFromBool(is_leap_february);
}

/// The days from 1970-01-01 to `day`, which is valid. The year of this count starts in March, so that the leap day
/// is its last one. An era is 400 years, after which the calendar repeats.
pub fn unix_days_of(day: Day) i64 {
    assert(day.is_valid());
    const is_before_march = day.month < constants.march;
    const year = @as(i64, day.year) - @intFromBool(is_before_march);
    const era = @divFloor(year, constants.years_per_era);
    const year_of_era = year - era * constants.years_per_era;
    const month = @mod(@as(i64, day.month) - constants.march, constants.months_per_year);
    const day_of_year = days_before_month(month) + day.day - 1;
    const leap_days = @divFloor(year_of_era, constants.years_per_leap_day) - @divFloor(year_of_era, constants.years_per_century);
    const day_of_era = year_of_era * constants.days_per_year + leap_days + day_of_year;
    return era * constants.days_per_era + day_of_era - constants.days_from_march_0000;
}

/// The day that is `unix_days` after 1970-01-01, or before it.
pub fn day_of(unix_days: i32) Day {
    const days = @as(i64, unix_days) + constants.days_from_march_0000;
    const era = @divFloor(days, constants.days_per_era);
    const day_of_era = days - era * constants.days_per_era;
    // Without the leap days, each year has 365 days.
    const leap_days = @divFloor(day_of_era, constants.days_per_four_years - 1) -
        @divFloor(day_of_era, constants.days_per_century) + @divFloor(day_of_era, constants.days_per_era - 1);
    const year_of_era = @divFloor(day_of_era - leap_days, constants.days_per_year);
    const first = year_of_era * constants.days_per_year + @divFloor(year_of_era, constants.years_per_leap_day) - @divFloor(year_of_era, constants.years_per_century);
    const day_of_year = day_of_era - first;
    const month = @divFloor(constants.months_per_span * day_of_year + constants.span_rounding, constants.days_per_span);
    const is_next_year = month >= constants.months_from_march;
    const day: Day = .{
        .year = @intCast(era * constants.years_per_era + year_of_era + @intFromBool(is_next_year)),
        .month = @intCast(@mod(month + constants.march - 1, constants.months_per_year) + 1),
        .day = @intCast(day_of_year - days_before_month(month) + 1),
    };
    assert(day.is_valid());
    return day;
}

/// The days from the first of March to the month that is `month` after it. The lengths from March on repeat as 31,
/// 30, 31, 30 and 31, which are 153 days in five months.
fn days_before_month(month: i64) i64 {
    assert(month >= 0 and month < constants.months_per_year);
    return @divFloor(constants.days_per_span * month + constants.span_rounding, constants.months_per_span);
}

// Tests.

const testing = std.testing;

test "each day has the number that PostgreSQL gives it" {
    // `SELECT day - '1970-01-01'::date`, from PostgreSQL 18.
    const samples = .{
        .{ Day{ .year = 1970, .month = 1, .day = 1 }, 0 },
        .{ Day{ .year = 2000, .month = 2, .day = 29 }, 11_016 },
        .{ Day{ .year = 1900, .month = 3, .day = 1 }, -25_508 },
        .{ Day{ .year = 2026, .month = 12, .day = 23 }, 20_810 },
        .{ Day{ .year = 0, .month = 1, .day = 1 }, -719_528 },
        .{ Day{ .year = -4713, .month = 11, .day = 24 }, -2_440_588 },
        .{ Day{ .year = 5_874_897, .month = 12, .day = 31 }, 2_145_042_905 },
    };
    inline for (samples) |sample| {
        try testing.expectEqual(@as(i64, sample[1]), unix_days_of(sample[0]));
        try testing.expectEqual(sample[0], day_of(sample[1]));
    }
}

test "the days of 800 years follow one another" {
    const first = unix_days_of(.{ .year = -400, .month = 1, .day = 1 });
    var expected: Day = .{ .year = -400, .month = 1, .day = 1 };
    for (0..2 * constants.days_per_era) |count| {
        const unix_days: i32 = @intCast(first + @as(i64, @intCast(count)));
        try testing.expectEqual(expected, day_of(unix_days));
        try testing.expectEqual(@as(i64, unix_days), unix_days_of(expected));
        expected.day += 1;
        if (expected.is_valid()) continue;
        expected.day = 1;
        expected.month = if (expected.month == constants.months_per_year) 1 else expected.month + 1;
        expected.year += @intFromBool(expected.month == 1);
    }
}

test "the first and the last number have a day" {
    for ([_]i32{ std.math.minInt(i32), std.math.maxInt(i32) }) |unix_days| {
        try testing.expectEqual(@as(i64, unix_days), unix_days_of(day_of(unix_days)));
    }
}

test "a day that no calendar has is not valid" {
    const faults = [_]Day{
        .{ .year = 2026, .month = 0, .day = 1 },  .{ .year = 2026, .month = 13, .day = 1 },
        .{ .year = 2026, .month = 1, .day = 0 },  .{ .year = 2026, .month = 1, .day = 32 },
        .{ .year = 2026, .month = 4, .day = 31 }, .{ .year = 2026, .month = 2, .day = 29 },
        .{ .year = 1900, .month = 2, .day = 29 }, .{ .year = -1, .month = 2, .day = 29 },
    };
    for (faults) |day| try testing.expect(!day.is_valid());
    for ([_]i32{ 2024, 2000, 0, -4 }) |year| try testing.expect((Day{ .year = year, .month = 2, .day = 29 }).is_valid());
}
