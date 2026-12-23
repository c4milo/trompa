//! An `interval`: a length of time in three parts. A month has 28 to 31 days, and a day can have 23 or 25 hours, so no
//! part can become another one.
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");

pub const Interval = struct {
    months: i32 = 0,
    days: i32 = 0,
    microseconds: i64 = 0,

    /// PostgreSQL 17 and later take these as longer and shorter than each interval. Older versions take the numbers
    /// as they are.
    pub const infinity: Interval = .{ .months = constants.day_infinity, .days = constants.day_infinity, .microseconds = constants.time_infinity };
    pub const negative_infinity: Interval = .{ .months = constants.day_negative_infinity, .days = constants.day_negative_infinity, .microseconds = constants.time_negative_infinity };

    /// PostgreSQL sends the parts from the shortest to the longest one (timestamp.c, `interval_send`).
    pub fn parse(bytes: []const u8) core.Reader.Error!Interval {
        var reader = core.Reader.init(bytes);
        const microseconds = try reader.int(i64);
        const days = try reader.int(i32);
        const months = try reader.int(i32);
        try reader.finish();
        return .{ .months = months, .days = days, .microseconds = microseconds };
    }

    /// Writes the length of the value, then its bytes. A write that fails writes nothing.
    pub fn write(self: Interval, writer: *core.Writer) core.Writer.Error!void {
        const start = writer.index;
        errdefer writer.index = start;
        try writer.int(i32, constants.interval_bytes);
        try writer.int(i64, self.microseconds);
        try writer.int(i32, self.days);
        try writer.int(i32, self.months);
    }
};
