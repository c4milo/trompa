const std = @import("std");
pub fn main(init: std.process.Init) !void {
    const count = 1_000_000;
    inline for (.{ std.Io.Clock.awake, std.Io.Clock.real }) |clock| {
        const start = std.Io.Clock.awake.now(init.io).nanoseconds;
        for (0..count) |_| std.mem.doNotOptimizeAway(clock.now(init.io).nanoseconds);
        const end = std.Io.Clock.awake.now(init.io).nanoseconds;
        std.debug.print("clock {s}: {d} ns a read, libc {}\n", .{ @tagName(clock), @divTrunc(end - start, count), @import("builtin").link_libc });
    }
}
