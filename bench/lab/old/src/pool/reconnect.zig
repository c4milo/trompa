//! Which endpoint the pool tries next for its connections to the primary, and when (docs/design.md §9, "Reconnect" and
//! "Failover"). `replica_choice.zig` is for those to the replicas.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");

pub const Reconnect = struct {
    endpoint_count: u8,
    wait_ns_min: u64,
    wait_ns_max: u64,
    /// The endpoint that the next connection tries. It is the one that worked last.
    endpoint: u8 = 0,
    /// The failures since the last connection that worked.
    failures: u32 = 0,
    /// A connection remembers this number when it starts. A failure of one that started before the last failure
    /// says nothing new.
    round: u32 = 0,
    retry_at_ns: u64 = 0,

    /// A connection that started in `round` did not work. `random` is any number.
    pub fn fail(self: *Reconnect, round: u32, random: u64, now_ns: u64) void {
        if (round != self.round) return;
        self.round +%= 1;
        self.failures +|= 1;
        self.endpoint = (self.endpoint + 1) % self.endpoint_count;
        // Each endpoint gets its try before the pool waits.
        const passes = self.failures / self.endpoint_count;
        if (self.failures % self.endpoint_count == 0) self.wait(passes - 1, random, now_ns);
    }

    pub fn succeed(self: *Reconnect) void {
        self.failures = 0;
    }

    /// A session ended that the pool did not end. A server that ends each session at once would otherwise see
    /// a new one at once.
    pub fn lose(self: *Reconnect, random: u64, now_ns: u64) void {
        self.wait(0, random, now_ns);
    }

    fn wait(self: *Reconnect, doublings: u32, random: u64, now_ns: u64) void {
        self.retry_at_ns = @max(self.retry_at_ns, next_try(self.wait_ns_min, self.wait_ns_max, doublings, random, now_ns));
    }
};

/// The time of the next try. Its wait is random, up to a bound that doubles from `wait_ns_min` to `wait_ns_max`.
pub fn next_try(wait_ns_min: u64, wait_ns_max: u64, doublings: u32, random: u64, now_ns: u64) u64 {
    assert(wait_ns_min > 0 and wait_ns_min <= wait_ns_max);
    var bound_ns = wait_ns_min;
    for (0..@min(doublings, limits.backoff_doublings_max)) |_| bound_ns = @min(bound_ns +| bound_ns, wait_ns_max);
    return now_ns +| 1 +| random % bound_ns;
}

// Tests.

const testing = std.testing;
const longest: u64 = std.math.maxInt(u64);

test "the wait doubles up to its bound, and a connection that works resets it" {
    var reconnect: Reconnect = .{ .endpoint_count = 1, .wait_ns_min = 8, .wait_ns_max = 30 };
    var now_ns: u64 = 0;
    for ([_]u64{ 8, 16, 30, 30, 30 }) |bound_ns| {
        reconnect.fail(reconnect.round, bound_ns - 1, now_ns);
        try testing.expectEqual(now_ns + bound_ns, reconnect.retry_at_ns);
        // The bound is the longest wait.
        reconnect.fail(reconnect.round -% 1, longest, now_ns);
        try testing.expectEqual(now_ns + bound_ns, reconnect.retry_at_ns);
        now_ns += bound_ns;
    }
    reconnect.succeed();
    reconnect.fail(reconnect.round, 8, now_ns);
    try testing.expectEqual(now_ns + 1, reconnect.retry_at_ns);
    reconnect.failures = longest_failures;
    reconnect.fail(reconnect.round, longest, now_ns);
    try testing.expect(reconnect.retry_at_ns <= now_ns + 30);
}

const longest_failures: u32 = std.math.maxInt(u32) - 1;

test "each endpoint gets a try before the pool waits" {
    var reconnect: Reconnect = .{ .endpoint_count = 3, .wait_ns_min = 8, .wait_ns_max = 8 };
    for ([_]u8{ 1, 2 }) |endpoint| {
        const round = reconnect.round;
        reconnect.fail(round, 0, 0);
        // A second connection that started with the first one fails too.
        reconnect.fail(round, 0, 0);
        try testing.expectEqual(endpoint, reconnect.endpoint);
        try testing.expectEqual(0, reconnect.retry_at_ns);
    }
    reconnect.fail(reconnect.round, 0, 0);
    try testing.expect(reconnect.endpoint == 0 and reconnect.retry_at_ns == 1);
    // The pool stays with the one that works.
    reconnect.fail(reconnect.round, 0, 1);
    reconnect.succeed();
    reconnect.lose(7, 1);
    try testing.expect(reconnect.endpoint == 1 and reconnect.retry_at_ns == 9);
}
