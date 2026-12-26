//! What the driver does with its loop, over a pool that asks for what a test says.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const loopback = @import("loopback");
const ScriptedPool = @import("scripted_pool.zig").ScriptedPool;
const require_backend = @import("program.zig").require_backend;
const testing = std.testing;

const Driver = trompa_rotor.Driver(ScriptedPool, .{});
/// One operation at a time.
const loop_options: rotor.Loop.Options = .{ .operations = 1, .entries = constants.small_ring_entries };
threadlocal var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;

/// A time of the program's clock.
fn at(monotonic_ns: u64) trompa.Now {
    return .{ .monotonic_ns = monotonic_ns, .unix_seconds = 0 };
}

test "an operation waits in the driver while the loop has no space" {
    try require_backend();
    var loop: rotor.Loop = undefined;
    try loop.init(&loop_memory, &loop_options);
    const listener = try rotor.sync.listen(&.ipv4(loopback.constants.loopback_ipv4, 0), .{ .backlog = ScriptedPool.sockets_max, .reuse_port = false });
    const port = (try rotor.sync.local_address(listener)).port;
    var connects: [ScriptedPool.sockets_max]trompa.Operation = undefined;
    var closes: [ScriptedPool.sockets_max]trompa.Operation = undefined;
    for (&connects, &closes, 0..) |*connect, *close, index| {
        connect.* = .{ .id = .{ .connection = @intCast(index), .kind = .connect }, .kind = .{ .connect = .{ .address = constants.loopback_ipv4, .port = port } } };
        close.* = .{ .id = .{ .connection = @intCast(index), .kind = .close }, .kind = .close };
    }
    var pool: ScriptedPool = .{ .operations = &connects };
    var driver: Driver = undefined;
    try driver.init(&pool, &loop);
    try run(&loop, &driver, &pool.connected);
    pool.operations = &closes;
    try run(&loop, &driver, &pool.closed_count);
    rotor.sync.close_now(listener);
    loop.deinit();
}

/// Runs until each socket has what it asked for. The loop has one operation at a time, and never fewer.
fn run(loop: *rotor.Loop, driver: *Driver, count: *const usize) !void {
    var events: [limits.events_per_tick_max]rotor.Event = undefined;
    for (0..limits.ticks_max) |_| {
        driver.drive(at(0));
        if (count.* == ScriptedPool.sockets_max) return testing.expectEqual(0, loop.in_flight());
        try testing.expectEqual(1, loop.in_flight());
        const found = try loop.tick(&events, limits.tick_ns_max);
        for (events[0..found]) |event| try testing.expect(driver.apply(event, at(0)));
    }
    return error.Stuck;
}

/// One connection of the driver to a socket of the test. The driver has a receive that waits for its bytes.
const Pair = struct {
    loop: rotor.Loop,
    pool: ScriptedPool,
    driver: Driver,
    bytes: [limits.pair_bytes_max]u8,
    /// The other end of the connection.
    peer: ?rotor.Descriptor,

    fn init(self: *Pair) !void {
        try require_backend();
        try self.loop.init(&loop_memory, &loop_options);
        const listener = try rotor.sync.listen(&.ipv4(loopback.constants.loopback_ipv4, 0), .{ .backlog = 1, .reuse_port = false });
        defer rotor.sync.close_now(listener);
        self.pool = .{};
        self.peer = null;
        try self.driver.init(&self.pool, &self.loop);
        const port = (try rotor.sync.local_address(listener)).port;
        try self.run(.connect, .{ .connect = .{ .address = constants.loopback_ipv4, .port = port } });
        try testing.expectEqual(1, self.pool.connected);
        try testing.expectEqual(1, self.loop.submit(&.{.accept(0, listener)}, &.{}));
        try self.tick();
    }

    /// Starts an operation of the pool, and runs until it ends.
    fn run(self: *Pair, kind: @FieldType(trompa.OperationId, "kind"), operation: @FieldType(trompa.Operation, "kind")) !void {
        self.pool.operations = &.{.{ .id = .{ .connection = 0, .kind = kind }, .kind = operation }};
        self.driver.drive(at(0));
        try self.tick();
    }

    /// Runs until the loop has nothing.
    fn tick(self: *Pair) !void {
        var events: [limits.events_per_tick_max]rotor.Event = undefined;
        for (0..limits.ticks_max) |_| {
            if (self.loop.in_flight() == 0) return;
            const found = try self.loop.tick(&events, limits.tick_ns_max);
            for (events[0..found]) |event| {
                if (!self.driver.apply(event, at(0))) self.peer = @intCast(try event.outcome());
            }
        }
        return error.Stuck;
    }

    fn deinit(self: *Pair) !void {
        try self.run(.close, .close);
        try testing.expectEqual(1, self.pool.closed_count);
        self.loop.deinit();
    }
};

test "the end of a stream is no failure" {
    var pair: Pair = undefined;
    try pair.init();
    rotor.sync.close_now(pair.peer.?);
    try pair.run(.receive, .{ .receive = &pair.bytes });
    try testing.expectEqual(0, pair.pool.received);
    try testing.expectEqual(0, pair.pool.failed);
    try pair.deinit();
}

test "a stream that breaks fails the receive and the send" {
    var pair: Pair = undefined;
    try pair.init();
    try pair.run(.send, .{ .send = "four" });
    try testing.expectEqual(4, pair.pool.sent);
    pair.pool.sent = null;
    // The peer closes its socket and drops what it has, so the kernel resets the connection.
    const now_and_never: std.posix.linger = .{ .onoff = 1, .linger = 0 };
    try std.posix.setsockopt(pair.peer.?, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&now_and_never));
    rotor.sync.close_now(pair.peer.?);
    try pair.run(.receive, .{ .receive = &pair.bytes });
    try testing.expectEqual(null, pair.pool.received);
    try testing.expectEqual(1, pair.pool.failed);
    // A program can have the signal of a broken stream, which ends it. Zig's start code turns that off.
    const ends_program: std.posix.Sigaction = .{ .handler = .{ .handler = std.posix.SIG.DFL }, .mask = std.posix.sigemptyset(), .flags = 0 };
    var before: std.posix.Sigaction = undefined;
    std.posix.sigaction(.PIPE, &ends_program, &before);
    defer std.posix.sigaction(.PIPE, &before, null);
    try pair.run(.send, .{ .send = "four" });
    try testing.expectEqual(null, pair.pool.sent);
    try testing.expectEqual(2, pair.pool.failed);
    try pair.deinit();
}

test "the loop waits for what is left of the deadline, on its own clock" {
    try require_backend();
    var loop: rotor.Loop = undefined;
    try loop.init(&loop_memory, &loop_options);
    var events: [1]rotor.Event = undefined;
    _ = try loop.tick(&events, 0);
    var pool: ScriptedPool = .{};
    var driver: Driver = undefined;
    try driver.init(&pool, &loop);
    driver.drive(at(1000));
    try testing.expectEqual(rotor.WaitLimit.none, driver.limit());
    for ([_]u64{ 0, 1000 }) |past_ns| {
        pool.deadline_ns = past_ns;
        try testing.expectEqual(rotor.WaitLimit.now, driver.limit());
    }
    // The program's clock started a second ago, and the loop's when the machine did.
    pool.deadline_ns = 1500;
    try testing.expectEqual(rotor.WaitLimit.at(loop.now_ns() + 500), driver.limit());
    pool.deadline_ns = std.math.maxInt(u64);
    try testing.expectEqual(rotor.WaitLimit.none, driver.limit());
    loop.deinit();
}
