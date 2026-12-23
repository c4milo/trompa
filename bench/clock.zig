//! The clock of the benchmark. On Linux it is `CLOCK_MONOTONIC`. On macOS that one steps by a microsecond, and
//! `CLOCK_UPTIME_RAW` steps by the 42 ns of the machine's own counter.
const std = @import("std");
const builtin = @import("builtin");

const is_linux = builtin.os.tag == .linux;
const system = if (is_linux) std.os.linux else std.c;
const clock = if (is_linux) system.CLOCK.MONOTONIC else system.CLOCK.UPTIME_RAW;

pub fn now_ns() u64 {
    var found: system.timespec = undefined;
    if (system.clock_gettime(clock, &found) != 0) unreachable;
    const seconds: u64 = @intCast(found.sec);
    return seconds * std.time.ns_per_s + @as(u64, @intCast(found.nsec));
}

test "the clock never goes back" {
    const first = now_ns();
    try std.testing.expect(now_ns() >= first);
}
