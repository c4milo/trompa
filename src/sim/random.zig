//! A source of bytes that gives the same ones on each run. No program may use it: the keys that come from it
//! are known.
const std = @import("std");
const stdx = @import("stdx");

pub const Counter = struct {
    count: u64 = 0,

    /// The crypto of a test. The counter stays where it is while a session uses it.
    pub fn context(self: *Counter) stdx.crypto.Context {
        return stdx.crypto.init(stdx.platform.CpuFeatures.detect(), .{ .ptr = self, .fillFn = fill });
    }

    fn fill(pointer: *anyopaque, bytes: []u8) void {
        const self: *Counter = @ptrCast(@alignCast(pointer));
        for (bytes) |*byte| {
            byte.* = @truncate(std.hash.int(self.count));
            self.count += 1;
        }
    }
};
