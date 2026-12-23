//! Which endpoint a connection to a replica tries, and when (docs/design.md §9, "Replicas"). Each endpoint has its own
//! failures and its own wait, because the other replicas still answer while one is away.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");
const reconnect = @import("reconnect.zig");

/// The replica connections at each endpoint, and whether the pool knows a primary there. The pool counts them anew before
/// each choice.
pub const Counts = struct {
    /// Those that start, that have a session, or that still close.
    held: [limits.endpoints_max]u8 = @splat(0),
    starting: [limits.endpoints_max]u8 = @splat(0),
    has_primary: [limits.endpoints_max]bool = @splat(false),
};

pub const ReplicaChoice = struct {
    endpoint_count: u8,
    wait_ns_min: u64,
    wait_ns_max: u64,
    endpoints: [limits.endpoints_max]Endpoint = @splat(.{}),

    const Endpoint = struct {
        /// The failures since the last connection that worked.
        failures: u32 = 0,
        /// A connection remembers this number when it starts. A failure of one that started before the last failure says
        /// nothing new.
        round: u32 = 0,
        retry_at_ns: u64 = 0,
    };

    /// The endpoint for one more connection, or null when none can have one now. It is one of those with the fewest
    /// connections, and `random` picks among them. So the pools of many programs do not all start at the same replica.
    pub fn choose(self: *const ReplicaChoice, counts: *const Counts, random: u64, now_ns: u64) ?u8 {
        var least: u8 = std.math.maxInt(u8);
        var ties: u64 = 0;
        for (0..self.endpoint_count) |index| {
            if (!self.can_try(counts, index, now_ns) or counts.held[index] > least) continue;
            ties = if (counts.held[index] < least) 1 else ties + 1;
            least = counts.held[index];
        }
        if (ties == 0) return null;
        var left = random % ties;
        for (0..self.endpoint_count) |index| {
            if (!self.can_try(counts, index, now_ns) or counts.held[index] != least) continue;
            if (left == 0) return @intCast(index);
            left -= 1;
        }
        unreachable;
    }

    fn can_try(self: *const ReplicaChoice, counts: *const Counts, index: usize, now_ns: u64) bool {
        const endpoint = &self.endpoints[index];
        if (counts.has_primary[index] or now_ns < endpoint.retry_at_ns) return false;
        // While an endpoint does not work, one connection tries it at a time.
        return endpoint.failures == 0 or counts.starting[index] == 0;
    }

    /// Whether no endpoint can have a replica that works: each failed last, or has the primary.
    pub fn is_exhausted(self: *const ReplicaChoice, counts: *const Counts) bool {
        for (self.endpoints[0..self.endpoint_count], counts.has_primary[0..self.endpoint_count]) |*endpoint, has_primary| {
            if (endpoint.failures == 0 and !has_primary) return false;
        }
        return true;
    }

    /// A connection to `index` that started in `round` did not work. `random` is any number.
    pub fn fail(self: *ReplicaChoice, index: u8, round: u32, random: u64, now_ns: u64) void {
        assert(index < self.endpoint_count);
        const endpoint = &self.endpoints[index];
        if (round != endpoint.round) return;
        endpoint.round +%= 1;
        endpoint.failures +|= 1;
        self.wait(endpoint, endpoint.failures - 1, random, now_ns);
    }

    pub fn succeed(self: *ReplicaChoice, index: u8) void {
        self.endpoints[index].failures = 0;
    }

    /// A session with `index` ended that the pool did not end, or its server is no replica any more. The endpoint counts
    /// as one that failed until a connection to it works.
    pub fn lose(self: *ReplicaChoice, index: u8, random: u64, now_ns: u64) void {
        assert(index < self.endpoint_count);
        const endpoint = &self.endpoints[index];
        endpoint.failures = @max(endpoint.failures, 1);
        self.wait(endpoint, 0, random, now_ns);
    }

    fn wait(self: *const ReplicaChoice, endpoint: *Endpoint, doublings: u32, random: u64, now_ns: u64) void {
        endpoint.retry_at_ns = @max(endpoint.retry_at_ns, reconnect.next_try(self.wait_ns_min, self.wait_ns_max, doublings, random, now_ns));
    }

    /// The first time after `now_ns` when an endpoint can get a try, or null.
    pub fn next_try(self: *const ReplicaChoice, now_ns: u64) ?u64 {
        var least: ?u64 = null;
        for (self.endpoints[0..self.endpoint_count]) |*endpoint| {
            if (endpoint.retry_at_ns > now_ns) least = @min(least orelse endpoint.retry_at_ns, endpoint.retry_at_ns);
        }
        return least;
    }
};

// Tests.

const testing = std.testing;

fn of(count: u8, wait_ns_min: u64, wait_ns_max: u64) ReplicaChoice {
    return .{ .endpoint_count = count, .wait_ns_min = wait_ns_min, .wait_ns_max = wait_ns_max };
}

test "a connection goes to an endpoint with the fewest, and chance picks among them" {
    const choice = of(3, 8, 30);
    var counts: Counts = .{};
    for (0..6) |random| try testing.expectEqual(random % 3, choice.choose(&counts, random, 0).?);
    counts.held = .{ 2, 1, 1 } ++ @as([limits.endpoints_max - 3]u8, @splat(0));
    for (0..4) |random| try testing.expectEqual(1 + random % 2, choice.choose(&counts, random, 0).?);
    counts.has_primary[1] = true;
    try testing.expectEqual(2, choice.choose(&counts, 0, 0));
    counts.has_primary = @splat(true);
    try testing.expectEqual(null, choice.choose(&counts, 0, 0));
}

test "an endpoint that failed waits, and then one connection tries it" {
    var choice = of(2, 8, 30);
    var counts: Counts = .{};
    counts.held[1] = 3;
    var now_ns: u64 = 5;
    for ([_]u64{ 8, 16, 30, 30 }) |bound_ns| {
        const round = choice.endpoints[0].round;
        choice.fail(0, round, bound_ns - 1, now_ns);
        // Another one that started with it says nothing new.
        choice.fail(0, round, bound_ns - 1, now_ns + 1);
        try testing.expectEqual(now_ns + bound_ns, choice.endpoints[0].retry_at_ns);
        try testing.expectEqual(now_ns + bound_ns, choice.next_try(now_ns));
        try testing.expectEqual(1, choice.choose(&counts, 0, now_ns + bound_ns - 1));
        now_ns += bound_ns;
        try testing.expectEqual(0, choice.choose(&counts, 0, now_ns));
        try testing.expectEqual(null, choice.next_try(now_ns));
    }
    counts.starting[0] = 1;
    try testing.expectEqual(1, choice.choose(&counts, 0, now_ns));
    choice.succeed(0);
    try testing.expectEqual(0, choice.choose(&counts, 0, now_ns));
}

test "no replica can answer once each endpoint failed, was lost, or has the primary" {
    var choice = of(3, 8, 30);
    var counts: Counts = .{};
    counts.has_primary[0] = true;
    try testing.expect(!choice.is_exhausted(&counts));
    choice.fail(1, 0, 0, 0);
    try testing.expect(!choice.is_exhausted(&counts));
    choice.lose(2, 3, 1);
    try testing.expectEqual(5, choice.endpoints[2].retry_at_ns);
    try testing.expect(choice.is_exhausted(&counts));
    choice.succeed(1);
    try testing.expect(!choice.is_exhausted(&counts));
}
