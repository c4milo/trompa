//! The choices of a test, which one seed fixes.
const std = @import("std");

pub const Draw = struct {
    state: u64,

    pub fn init(seed: u64) Draw {
        return .{ .state = std.hash.int(seed +% 1) };
    }

    /// The next number of the sequence, below `bound`.
    pub fn below(self: *Draw, bound: usize) usize {
        self.state = std.hash.int(self.state +% std.math.maxInt(u32));
        return @intCast(self.state % bound);
    }

    pub fn flip(self: *Draw) bool {
        return self.once_in(1 << 1);
    }

    /// Whether something happens that happens once in `count` times.
    pub fn once_in(self: *Draw, count: usize) bool {
        return self.below(count) == 0;
    }
};
