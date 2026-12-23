//! A `timestamptz`, which is one moment, and a `timestamp`, which is a day and a time that some clock showed.
//! PostgreSQL gives both one form, and only the first one has a place in time.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const Date = @import("date.zig").Date;
const Time = @import("time.zig").Time;

pub const Timestamp = struct {
    /// Microseconds since 1970-01-01 00:00 UTC. The largest and the smallest number are `infinity` and
    /// `negative_infinity`, and no time.
    unix_microseconds: i64,

    /// The moment has no number of microseconds that both Unix time and PostgreSQL can hold in 64 bits.
    pub const Error = error{TimestampOutOfRange};

    /// PostgreSQL's `infinity`, which is later than each time, and `-infinity`, which is earlier.
    pub const infinity: Timestamp = .{ .unix_microseconds = constants.time_infinity };
    pub const negative_infinity: Timestamp = .{ .unix_microseconds = constants.time_negative_infinity };

    pub fn from_unix_seconds(seconds: i64) Error!Timestamp {
        const microseconds = std.math.mul(i64, seconds, constants.microseconds_per_second) catch return error.TimestampOutOfRange;
        const timestamp: Timestamp = .{ .unix_microseconds = microseconds };
        assert(timestamp.is_finite());
        return timestamp;
    }

    /// Whether this is a time, and not one of the two infinities.
    pub fn is_finite(self: Timestamp) bool {
        return is_time(self.unix_microseconds);
    }

    /// The moment from PostgreSQL's number, which counts from 2000. PostgreSQL can hold times to the end
    /// of 294276, and a count from 1970 ends in January 294247.
    pub fn from_postgres(microseconds: i64) Error!Timestamp {
        return .{ .unix_microseconds = try count_from_1970(microseconds) };
    }

    pub fn to_postgres(self: Timestamp) Error!i64 {
        return count_from_2000(self.unix_microseconds);
    }

    /// Writes the moment in UTC by RFC 3339, such as `2026-12-23T05:31:05.25Z`: `{f}` in a format string. That
    /// standard has no year before the first one, so ` BC` then follows as in PostgreSQL.
    pub fn format(self: Timestamp, writer: anytype) @TypeOf(writer.*).Error!void {
        return write_count(writer, self.unix_microseconds, "Z");
    }
};

/// A `timestamp` without a time zone. Its type says nothing of where the clock was, so it is no moment.
pub const LocalTimestamp = struct {
    /// Microseconds from 1970-01-01 00:00 on the same clock. The largest and the smallest number are `infinity` and
    /// `negative_infinity`, and no time.
    microseconds: i64,

    pub const Error = Timestamp.Error;

    pub const infinity: LocalTimestamp = .{ .microseconds = constants.time_infinity };
    pub const negative_infinity: LocalTimestamp = .{ .microseconds = constants.time_negative_infinity };

    pub fn from_parts(date: Date, time: Time) (Error || Time.Error)!LocalTimestamp {
        if (!time.is_valid()) return error.TimeOutOfRange;
        // The two infinities of a date are out of range here, as each day is that is so far away.
        const days = std.math.mul(i64, date.unix_days, constants.microseconds_per_day) catch return error.TimestampOutOfRange;
        const microseconds = std.math.add(i64, days, time.microseconds) catch return error.TimestampOutOfRange;
        return if (is_time(microseconds)) .{ .microseconds = microseconds } else error.TimestampOutOfRange;
    }

    /// Whether this is a time, and not one of the two infinities.
    pub fn is_finite(self: LocalTimestamp) bool {
        return is_time(self.microseconds);
    }

    pub fn from_postgres(microseconds: i64) Error!LocalTimestamp {
        return .{ .microseconds = try count_from_1970(microseconds) };
    }

    pub fn to_postgres(self: LocalTimestamp) Error!i64 {
        return count_from_2000(self.microseconds);
    }

    /// Writes the day and the time by ISO 8601, such as `2026-12-23T05:31:05.25`: `{f}` in a format string.
    pub fn format(self: LocalTimestamp, writer: anytype) @TypeOf(writer.*).Error!void {
        return write_count(writer, self.microseconds, "");
    }
};

fn is_time(microseconds: i64) bool {
    return microseconds != constants.time_infinity and microseconds != constants.time_negative_infinity;
}

fn count_from_1970(postgres_microseconds: i64) Timestamp.Error!i64 {
    // The count from 1970 is larger, so only a late time has none.
    const end = constants.time_infinity - constants.postgres_epoch_microseconds;
    if (postgres_microseconds > constants.time_negative_infinity and postgres_microseconds < end) return postgres_microseconds + constants.postgres_epoch_microseconds;
    return if (is_time(postgres_microseconds)) error.TimestampOutOfRange else postgres_microseconds;
}

fn count_from_2000(microseconds: i64) Timestamp.Error!i64 {
    if (!is_time(microseconds)) return microseconds;
    const postgres_microseconds = std.math.sub(i64, microseconds, constants.postgres_epoch_microseconds) catch return error.TimestampOutOfRange;
    assert(postgres_microseconds != constants.time_infinity);
    return if (is_time(postgres_microseconds)) postgres_microseconds else error.TimestampOutOfRange;
}

/// Writes the day and the time of a count from 1970, and then `zone`.
fn write_count(writer: anytype, microseconds: i64, zone: []const u8) @TypeOf(writer.*).Error!void {
    if (!is_time(microseconds)) return writer.writeAll(if (microseconds > 0) "infinity" else "-infinity");
    const days = @divFloor(microseconds, constants.microseconds_per_day);
    const date: Date = .{ .unix_days = @intCast(days) };
    const day = date.to_calendar().?;
    try day.format(writer);
    try writer.writeByte('T');
    try (Time{ .microseconds = @mod(microseconds, constants.microseconds_per_day) }).format(writer);
    try writer.writeAll(zone);
    if (day.is_before_christ()) try writer.writeAll(" BC");
}

// Tests. The numbers of PostgreSQL come from `timestamptz_send` of PostgreSQL 16.

const testing = std.testing;
const epoch_of_postgres: i64 = 946_684_800_000_000;

test "a moment counts from 1970, and PostgreSQL's number counts from 2000" {
    const pairs = [_][2]i64{
        .{ 0, -epoch_of_postgres },
        .{ epoch_of_postgres, 0 },
        .{ -210_866_803_200_000_000, -211_813_488_000_000_000 },
        .{ std.math.maxInt(i64) - 1, std.math.maxInt(i64) - 1 - epoch_of_postgres },
        .{ std.math.minInt(i64) + epoch_of_postgres + 1, std.math.minInt(i64) + 1 },
        .{ Timestamp.infinity.unix_microseconds, std.math.maxInt(i64) },
        .{ Timestamp.negative_infinity.unix_microseconds, std.math.minInt(i64) },
    };
    for (pairs) |pair| {
        const timestamp: Timestamp = .{ .unix_microseconds = pair[0] };
        try testing.expectEqual(pair[1], try timestamp.to_postgres());
        try testing.expectEqual(timestamp, try Timestamp.from_postgres(pair[1]));
    }
}

test "a moment that only one of the two counts can hold is refused" {
    const last_of_postgres: i64 = 9_223_371_331_199_999_999;
    for ([_]i64{ last_of_postgres, std.math.maxInt(i64) - 1, std.math.maxInt(i64) - epoch_of_postgres }) |number| {
        try testing.expectError(error.TimestampOutOfRange, Timestamp.from_postgres(number));
    }
    for ([_]i64{ std.math.minInt(i64) + 1, std.math.minInt(i64) + epoch_of_postgres }) |number| {
        const timestamp: Timestamp = .{ .unix_microseconds = number };
        try testing.expectError(error.TimestampOutOfRange, timestamp.to_postgres());
    }
}

test "seconds become microseconds, up to the last that fit" {
    const last = @divTrunc(std.math.maxInt(i64), constants.microseconds_per_second);
    try testing.expectEqual(@as(i64, -1_000_000), (try Timestamp.from_unix_seconds(-1)).unix_microseconds);
    try testing.expectEqual(last * constants.microseconds_per_second, (try Timestamp.from_unix_seconds(last)).unix_microseconds);
    for ([_]i64{ last + 1, -last - 1, std.math.maxInt(i64), std.math.minInt(i64) }) |seconds| {
        try testing.expectError(error.TimestampOutOfRange, Timestamp.from_unix_seconds(seconds));
    }
}

test "the infinities are no times" {
    try testing.expect(!Timestamp.infinity.is_finite() and !Timestamp.negative_infinity.is_finite());
    try testing.expect((Timestamp{ .unix_microseconds = 0 }).is_finite());
}

test "a local timestamp has the count of a moment, and its own parts" {
    const date = try Date.from_calendar(2026, 12, 23);
    const time = try Time.from_clock(5, 31, 5, 1);
    const local = try LocalTimestamp.from_parts(date, time);
    try testing.expectEqual(@as(i64, 1_798_003_865_000_001), local.microseconds);
    try testing.expectEqual(@as(i64, 1_798_003_865_000_001 - epoch_of_postgres), try local.to_postgres());
    try testing.expectEqual(local, try LocalTimestamp.from_postgres(try local.to_postgres()));
    try testing.expect(local.is_finite() and !LocalTimestamp.infinity.is_finite());
    try testing.expectError(error.TimestampOutOfRange, LocalTimestamp.from_parts(.infinity, time));
    try testing.expectError(error.TimeOutOfRange, LocalTimestamp.from_parts(date, .{ .microseconds = -1 }));
    try testing.expectError(error.TimestampOutOfRange, LocalTimestamp.from_parts(.{ .unix_days = std.math.maxInt(i32) - 1 }, time));
}

test "a moment is written by RFC 3339, and a local timestamp has no zone" {
    const count = 1_798_003_865_250_000;
    try testing.expectFmt("2026-12-23T05:31:05.25Z", "{f}", .{Timestamp{ .unix_microseconds = count }});
    try testing.expectFmt("2026-12-23T05:31:05.25", "{f}", .{LocalTimestamp{ .microseconds = count }});
    try testing.expectFmt("1969-12-31T23:59:59.999999Z", "{f}", .{Timestamp{ .unix_microseconds = -1 }});
    try testing.expectFmt("4714-11-24T00:00:00Z BC", "{f}", .{Timestamp{ .unix_microseconds = -210_866_803_200_000_000 }});
    try testing.expectFmt("infinity -infinity", "{f} {f}", .{ Timestamp.infinity, LocalTimestamp.negative_infinity });
    try testing.expectFmt("294247-01-10T04:00:54.775806Z", "{f}", .{Timestamp{ .unix_microseconds = std.math.maxInt(i64) - 1 }});
}
