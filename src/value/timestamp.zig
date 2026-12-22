//! A `timestamptz`: one moment, with no time zone of its own.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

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
        return self.unix_microseconds != constants.time_infinity and
            self.unix_microseconds != constants.time_negative_infinity;
    }

    /// The moment from PostgreSQL's number, which counts from 2000. PostgreSQL can hold times to the end
    /// of 294276, and a count from 1970 ends in January 294247.
    pub fn from_postgres(microseconds: i64) Error!Timestamp {
        if (microseconds == constants.time_infinity) return infinity;
        if (microseconds == constants.time_negative_infinity) return negative_infinity;
        const unix = std.math.add(i64, microseconds, constants.postgres_epoch_microseconds) catch return error.TimestampOutOfRange;
        const timestamp: Timestamp = .{ .unix_microseconds = unix };
        return if (timestamp.is_finite()) timestamp else error.TimestampOutOfRange;
    }

    pub fn to_postgres(self: Timestamp) Error!i64 {
        if (!self.is_finite()) return self.unix_microseconds;
        const microseconds = std.math.sub(i64, self.unix_microseconds, constants.postgres_epoch_microseconds) catch return error.TimestampOutOfRange;
        assert(microseconds != constants.time_infinity);
        return if (microseconds == constants.time_negative_infinity) error.TimestampOutOfRange else microseconds;
    }
};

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
