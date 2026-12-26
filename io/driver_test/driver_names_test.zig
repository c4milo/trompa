//! What the driver does with a resolver, over one that answers as a test says.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const constants = @import("constants.zig");
const ScriptedPool = @import("scripted_pool.zig").ScriptedPool;
const require_backend = @import("program.zig").require_backend;
const testing = std.testing;

const Family = enum { ipv4, ipv6 };
const Found = struct { family: Family, octets: [constants.address_bytes]u8 };

/// It holds a few questions, and it has each answer at once or never.
const ScriptedResolver = struct {
    const questions_max: usize = 2;
    pub const Handle = packed struct(u32) { index: u32 };
    pub const Question = struct {
        kind: Kind,

        pub fn parse(text: []const u8, kind: Kind) error{BadName}!Question {
            return if (text.len == 0) error.BadName else .{ .kind = kind };
        }
    };
    const Kind = enum { a, aaaa };
    const Result = struct { handle: Handle, outcome: union(enum) { answer: struct { addresses: []const Found }, failure } };

    ipv4: ?[]const Found = null,
    ipv6: ?[]const Found = null,
    is_silent: bool = false,
    asked: u32 = 0,
    results: [questions_max]Result = undefined,
    results_count: usize = 0,
    /// The questions that hold a place. The end of a result that is taken makes one free.
    questions_count: usize = 0,

    pub fn start(self: *ScriptedResolver, question: *const Question, _: u64) error{NoSlot}!Handle {
        if (self.questions_count == questions_max) return error.NoSlot;
        self.questions_count += 1;
        self.asked += 1;
        const handle: Handle = .{ .index = self.asked };
        const addresses = if (question.kind == .a) self.ipv4 else self.ipv6;
        if (!self.is_silent) self.end(.{ .handle = handle, .outcome = if (addresses) |some| .{ .answer = .{ .addresses = some } } else .failure });
        return handle;
    }

    fn end(self: *ScriptedResolver, result: Result) void {
        self.results[self.results_count] = result;
        self.results_count += 1;
    }

    pub fn cancel(self: *ScriptedResolver, handle: Handle, _: u64) void {
        self.end(.{ .handle = handle, .outcome = .failure });
    }

    pub fn apply(_: *ScriptedResolver, _: rotor.Event, _: u64) bool {
        return false;
    }

    pub fn take(self: *ScriptedResolver, _: u64) ?Result {
        if (self.results_count == 0) return null;
        self.results_count -= 1;
        self.questions_count -= 1;
        return self.results[self.results_count];
    }
};

const Driver = trompa_rotor.Driver(ScriptedPool, .{ .Resolver = ScriptedResolver });
const loop_options: rotor.Loop.Options = .{ .operations = 1 };
threadlocal var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;
const now: trompa.Now = .{ .monotonic_ns = 1, .unix_seconds = 0 };

const Bench = struct {
    loop: rotor.Loop,
    pool: ScriptedPool,
    resolver: ScriptedResolver,
    driver: Driver,

    fn init(self: *Bench, resolver: ScriptedResolver) !void {
        try require_backend();
        try self.loop.init(&loop_memory, &loop_options);
        self.pool = .{};
        self.resolver = resolver;
        self.driver.init_with_resolver(&self.pool, &self.loop, &self.resolver);
    }

    fn ask(self: *Bench, name: []const u8) void {
        self.run(&.{.{ .id = .{ .connection = 1, .kind = .resolve }, .kind = .{ .resolve = name } }});
    }

    fn run(self: *Bench, operations: []const trompa.Operation) void {
        self.pool.operations = operations;
        self.driver.drive(now);
    }
};

/// The address that ends with `last`.
fn found(family: Family, last: u8) Found {
    return .{ .family = family, .octets = .{last} ** constants.address_bytes };
}

test "a name gives its addresses of both families in turn, and IPv6 comes first" {
    var bench: Bench = undefined;
    try bench.init(.{ .ipv4 = &.{ found(.ipv4, 1), found(.ipv4, 2), found(.ipv4, 3) }, .ipv6 = &.{ found(.ipv6, 6), found(.ipv6, 7) } });
    bench.ask("db.test");
    try testing.expectEqual(5, bench.pool.address_count);
    for (bench.pool.addresses[0..5], [_]u8{ 6, 1, 7, 2, 3 }) |*address, last| {
        try testing.expectEqual([_]u8{last} ** 16, address.bytes);
        try testing.expect((address.family == .ipv6) == (last >= 6));
    }
    // The pool can have more work now.
    try testing.expectEqual(rotor.WaitLimit.now, bench.driver.limit());
    bench.loop.deinit();
}

test "a name gives no more addresses than the pool takes" {
    var bench: Bench = undefined;
    try bench.init(.{ .ipv4 = &(.{found(.ipv4, 4)} ** 20), .ipv6 = &(.{found(.ipv6, 6)} ** 20) });
    bench.ask("db.test");
    try testing.expectEqual(ScriptedPool.addresses_max, bench.pool.address_count);
    bench.resolver.ipv6 = null;
    bench.ask("db.test");
    try testing.expectEqual(ScriptedPool.addresses_max, bench.pool.address_count);
    bench.loop.deinit();
}

test "a name fails when neither family has an address, when it is no name, and when the resolver has no space" {
    var bench: Bench = undefined;
    try bench.init(.{});
    bench.ask("db.test");
    try testing.expectEqual(1, bench.pool.failed);
    bench.ask("");
    try testing.expectEqual(2, bench.pool.failed);
    try testing.expectEqual(2, bench.resolver.asked);
    bench.resolver.questions_count = ScriptedResolver.questions_max;
    bench.ask("db.test");
    try testing.expectEqual(3, bench.pool.failed);
    bench.loop.deinit();
}

test "a name keeps no address of the one before" {
    var bench: Bench = undefined;
    try bench.init(.{ .ipv4 = &.{found(.ipv4, 4)} });
    bench.ask("db.test");
    try testing.expectEqual(1, bench.pool.address_count);
    // The resolver has space for the IPv6 question alone, which finds nothing.
    bench.resolver.questions_count = ScriptedResolver.questions_max - 1;
    bench.ask("other.test");
    try testing.expectEqual(3, bench.resolver.asked);
    try testing.expectEqual(1, bench.pool.failed);
    bench.loop.deinit();
}

test "a connection that closes ends its questions, and their places are free again" {
    var bench: Bench = undefined;
    try bench.init(.{ .is_silent = true });
    for (1..4) |round| {
        bench.ask("db.test");
        try testing.expectEqual(2 * round, bench.resolver.asked);
        bench.run(&.{.{ .id = .{ .connection = 1, .kind = .close }, .kind = .close }});
        // The resolve ends first, and then the close.
        try testing.expectEqual(round, bench.pool.failed);
        try testing.expectEqual(round, bench.pool.closed_count);
        try testing.expectEqual(0, bench.resolver.questions_count);
    }
    bench.loop.deinit();
}
