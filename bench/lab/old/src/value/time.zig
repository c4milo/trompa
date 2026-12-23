//! A `time`: a time of the day, with no day and no time zone.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

pub const Time = struct {
    /// Microseconds since midnight, up to 24:00, which is a value of its own in PostgreSQL.
    microseconds: i64,

    /// The number is below zero or after 24:00.
    pub const Error = error{TimeOutOfRange};

    /// Takes 24:00:00 and, as PostgreSQL does, nothing after it. A second is 0 to 59.
    pub fn from_clock(hour: u8, minute: u8, second: u8, microsecond: u32) Error!Time {
        if (minute >= constants.minutes_per_hour or second >= constants.seconds_per_minute) return error.TimeOutOfRange;
        if (microsecond >= constants.microseconds_per_second) return error.TimeOutOfRange;
        const minutes = @as(i64, hour) * constants.minutes_per_hour + minute;
        const seconds = minutes * constants.seconds_per_minute + second;
        const time: Time = .{ .microseconds = seconds * constants.microseconds_per_second + microsecond };
        return if (time.is_valid()) time else error.TimeOutOfRange;
    }

    pub fn is_valid(self: Time) bool {
        return self.microseconds >= 0 and self.microseconds <= constants.microseconds_per_day;
    }

    /// Writes a valid time as PostgreSQL does, such as `05:31:05` or `05:31:05.25`: `{f}` in a format string.
    pub fn format(self: Time, writer: anytype) @TypeOf(writer.*).Error!void {
        if (!self.is_valid()) return writer.print("{d} microseconds", .{self.microseconds});
        const seconds = @divFloor(self.microseconds, constants.microseconds_per_second);
        const minutes = @divFloor(seconds, constants.seconds_per_minute);
        const clock = [_]i64{ @divFloor(minutes, constants.minutes_per_hour), @mod(minutes, constants.minutes_per_hour), @mod(seconds, constants.seconds_per_minute) };
        // A signed number would get a plus.
        for (clock, [_][]const u8{ "", ":", ":" }) |part, before| try writer.print("{s}{d:0>2}", .{ before, @as(u64, @intCast(part)) });
        const fraction: u64 = @intCast(@mod(self.microseconds, constants.microseconds_per_second));
        if (fraction > 0) try write_fraction(writer, fraction);
    }
};

/// Writes the point and the digits of `microseconds`, with no zero at the end.
fn write_fraction(writer: anytype, microseconds: u64) @TypeOf(writer.*).Error!void {
    assert(microseconds > 0 and microseconds < constants.microseconds_per_second);
    var digits: [constants.microsecond_digits]u8 = undefined;
    var left = microseconds;
    for (0..digits.len) |index| {
        digits[digits.len - 1 - index] = @intCast('0' + left % constants.decimal_base);
        left /= constants.decimal_base;
    }
    try writer.print(".{s}", .{std.mem.trimEnd(u8, &digits, "0")});
}

// Tests.

const testing = std.testing;

test "a time comes from a clock" {
    try testing.expectEqual(@as(i64, 0), (try Time.from_clock(0, 0, 0, 0)).microseconds);
    try testing.expectEqual(@as(i64, 86_399_999_999), (try Time.from_clock(23, 59, 59, 999_999)).microseconds);
    try testing.expectEqual(@as(i64, 86_400_000_000), (try Time.from_clock(24, 0, 0, 0)).microseconds);
    const faults = .{ .{ 24, 0, 0, 1 }, .{ 25, 0, 0, 0 }, .{ 1, 60, 0, 0 }, .{ 1, 0, 60, 0 }, .{ 1, 0, 0, 1_000_000 } };
    inline for (faults) |fault| {
        try testing.expectError(error.TimeOutOfRange, Time.from_clock(fault[0], fault[1], fault[2], fault[3]));
    }
}

test "a time is written as PostgreSQL writes it" {
    try testing.expectFmt("00:00:00", "{f}", .{try Time.from_clock(0, 0, 0, 0)});
    try testing.expectFmt("05:31:05.25", "{f}", .{try Time.from_clock(5, 31, 5, 250_000)});
    try testing.expectFmt("23:59:59.000001", "{f}", .{try Time.from_clock(23, 59, 59, 1)});
    try testing.expectFmt("24:00:00", "{f}", .{try Time.from_clock(24, 0, 0, 0)});
    try testing.expectFmt("-1 microseconds", "{f}", .{Time{ .microseconds = -1 }});
}
