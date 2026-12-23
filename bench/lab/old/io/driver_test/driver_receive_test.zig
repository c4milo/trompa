//! How the driver receives, over a pool that asks for what a test says. The other end of the connection is a socket of the test.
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
const loop_options: rotor.Loop.Options = .{ .operations = limits.link_operations_max };
threadlocal var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;
threadlocal var driver_memory: Driver = undefined;
const now: trompa.Now = .{ .monotonic_ns = 0, .unix_seconds = 0 };

/// One connection of the driver, and its other end.
const Link = struct {
    loop: rotor.Loop,
    pool: ScriptedPool,
    driver: *Driver,
    peer: ?rotor.Descriptor,
    /// Whether the test has taken each shared buffer.
    has_buffers: bool,
    bytes: [limits.link_bytes_max]u8,

    fn init(self: *Link) !void {
        try require_backend();
        try self.loop.init(&loop_memory, &loop_options);
        const listener = try rotor.sync.listen(&.ipv4(loopback.constants.loopback_ipv4, 0), .{ .backlog = 1, .reuse_port = false });
        defer rotor.sync.close_now(listener);
        self.pool = .{};
        self.peer = null;
        self.has_buffers = false;
        self.driver = &driver_memory;
        try self.driver.init(&self.pool, &self.loop);
        const port = (try rotor.sync.local_address(listener)).port;
        try testing.expectEqual(1, self.loop.submit(&.{.accept(0, listener)}, &.{}));
        self.ask(.connect, .{ .connect = .{ .address = constants.loopback_ipv4, .port = port } });
        for (0..limits.ticks_max) |_| {
            if (self.pool.connected == 1 and self.peer != null) return;
            try self.tick();
        }
        return error.Stuck;
    }

    fn ask(self: *Link, kind: @FieldType(trompa.OperationId, "kind"), operation: @FieldType(trompa.Operation, "kind")) void {
        self.pool.operations = &.{.{ .id = .{ .connection = 0, .kind = kind }, .kind = operation }};
        self.driver.drive(now);
    }

    /// One round of the loop.
    fn tick(self: *Link) !void {
        self.driver.drive(now);
        var events: [limits.events_per_tick_max]rotor.Event = undefined;
        const found = try self.loop.tick(&events, limits.tick_ns_max);
        for (events[0..found]) |event| {
            if (self.driver.apply(event, now)) continue;
            if (event.flags.buffer) continue;
            if (event.outcome()) |peer| self.peer = @intCast(peer) else |err| switch (err) {
                // A test ends its timers.
                error.Canceled => {},
                error.BuffersExhausted => self.has_buffers = true,
                else => return err,
            }
        }
    }

    /// Takes each shared buffer, as many connections that are behind can. The driver sends, and the test receives.
    fn take_buffers(self: *Link) !void {
        const group = self.driver.internal.shared.group.?;
        try testing.expectEqual(1, self.loop.submit(&.{.receive_group(0, self.peer.?, group)}, &.{}));
        for (0..limits.ticks_max) |_| {
            if (self.has_buffers) return;
            self.pool.sent = null;
            self.ask(.send, .{ .send = "x" });
            while (self.pool.sent == null) try self.tick();
        }
        return error.Stuck;
    }

    /// Asks for bytes, and runs until some are there. Null says that the receive failed.
    fn receive(self: *Link, bytes_max: usize) !?[]const u8 {
        const failed = self.pool.failed;
        self.pool.received = null;
        self.ask(.receive, .{ .receive = self.bytes[0..bytes_max] });
        for (0..limits.ticks_max) |_| {
            if (self.pool.received) |count| return self.bytes[0..count];
            if (self.pool.failed > failed) return null;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Sends bytes from the other end, as many as its socket takes now.
    fn send(self: *Link, bytes: []const u8) !usize {
        const answer = std.posix.system.write(self.peer.?, bytes.ptr, bytes.len);
        return switch (std.posix.errno(answer)) {
            .SUCCESS => @intCast(answer),
            .AGAIN => 0,
            else => error.PeerFailed,
        };
    }

    fn send_whole(self: *Link, text: []const u8) !void {
        try testing.expectEqual(text.len, try self.send(text));
    }

    fn expect_answer(self: *Link, text: []const u8) !void {
        try self.send_whole(text);
        try testing.expectEqualStrings(text, (try self.receive(self.bytes.len)).?);
    }

    /// Has short answers until the receive of the connection stays in the loop.
    fn make_short(self: *Link) !void {
        for (0..constants.answers_before_shared) |_| {
            try testing.expectEqual(null, self.staying());
            try self.expect_answer("one");
        }
        try self.expect_answer("two");
        try testing.expect(self.staying() != null);
    }

    fn staying(self: *const Link) ?rotor.Handle {
        return self.driver.internal.sockets[0].receiving.staying;
    }

    /// Runs until the connection has bytes that the pool did not ask for.
    fn wait_for_kept(self: *Link) !void {
        for (0..limits.ticks_max) |_| {
            if (self.driver.internal.sockets[0].receiving.first_kept != null) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Ends the stream. A peer that breaks it drops what it has, so the kernel resets the connection.
    fn close_peer(self: *Link, is_broken: bool) !void {
        const now_and_never: std.posix.linger = .{ .onoff = 1, .linger = 0 };
        if (is_broken) try std.posix.setsockopt(self.peer.?, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&now_and_never));
        rotor.sync.close_now(self.peer.?);
        self.peer = null;
    }

    /// Closes the connection. Then the loop has nothing of the driver.
    fn deinit(self: *Link) !void {
        self.ask(.close, .close);
        for (0..limits.ticks_max) |_| {
            if (self.pool.closed == 1 and self.loop.in_flight() == 0) break;
            try self.tick();
        } else return error.Stuck;
        try self.end();
    }

    /// The loop has nothing of a driver whose connections have ended.
    fn end(self: *Link) !void {
        try testing.expect(!self.driver.internal.shared.is_provided);
        if (self.peer) |peer| rotor.sync.close_now(peer);
        self.loop.deinit();
    }
};

test "a connection with short answers leaves one receive in the loop" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    const first = link.staying();
    // More answers than there are buffers, so each buffer goes back. All of them come from one receive.
    for (0..constants.shared_buffers + 1) |_| try link.expect_answer("three");
    try testing.expectEqual(first, link.staying());
    // Bytes can come before the pool asks for them. A receive that has less space than there are bytes leaves the rest.
    try link.send_whole("four");
    try link.wait_for_kept();
    try testing.expectEqualStrings("fo", (try link.receive(2)).?);
    try testing.expectEqualStrings("ur", (try link.receive(link.bytes.len)).?);
    try testing.expectEqual(first, link.staying());
    try link.deinit();
}

test "a long answer comes whole and in order, and then each receive is one of its own" {
    var link: Link = undefined;
    try link.init();
    // The first bytes come from the shared buffers, more than all of them hold. The rest comes in the pool's own.
    for (0..constants.answers_long) |_| {
        try link.make_short();
        var sent: usize = 0;
        var received: usize = 0;
        for (0..limits.ticks_max) |_| {
            if (sent < constants.long_answer.len) sent += try link.send(constants.long_answer[sent..]);
            const bytes = (try link.receive(link.bytes.len)).?;
            try testing.expectEqualSlices(u8, constants.long_answer[received..][0..bytes.len], bytes);
            received += bytes.len;
            if (received == constants.long_answer.len) break;
        }
        try testing.expectEqual(constants.long_answer.len, received);
        // The receive that stayed can end after its last bytes.
        for (0..constants.quiet_ticks) |_| try link.tick();
        try testing.expectEqual(null, link.staying());
    }
    try link.deinit();
}

test "a long answer that comes by itself starts the count of the short ones again" {
    var link: Link = undefined;
    try link.init();
    for (1..constants.answers_before_shared) |_| try link.expect_answer("one");
    try link.expect_answer(constants.long_answer[0..constants.shared_buffer_bytes]);
    try link.make_short();
    try link.deinit();
}

test "a long answer ends the short ones, also when the loop has ended the receive" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    const staying = link.staying().?;
    const text = constants.long_answer[0..constants.shared_buffer_bytes];
    try link.send_whole(text);
    var events: [limits.events_per_tick_max]rotor.Event = undefined;
    for (0..limits.ticks_max) |_| {
        if (try link.loop.tick(&events, limits.tick_ns_max) > 0) break;
    } else return error.Stuck;
    // The kernel can end such a receive with each answer. Here the test says so, and ends it.
    events[0].flags.more = false;
    try testing.expect(link.driver.apply(events[0], now));
    link.loop.cancel(staying);
    while (link.loop.in_flight() > 0) _ = try link.loop.tick(&events, limits.tick_ns_max);
    try testing.expectEqualStrings(text, (try link.receive(link.bytes.len)).?);
    try link.make_short();
    try link.deinit();
}

test "a connection that is behind does not take the buffers of the others" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    for ([_][]const u8{ "first", "second" }) |text| {
        try link.send_whole(text);
        // Each text comes in an event of its own.
        for (0..constants.quiet_ticks) |_| try link.tick();
    }
    try testing.expectEqual(null, link.staying());
    try testing.expectEqualStrings("firstsecond", (try link.receive(link.bytes.len)).?);
    try link.make_short();
    try link.deinit();
}

/// The end of a stream while the receive stays: no bytes, or null for one that breaks.
fn expect_end(link: *Link, is_broken: bool) !void {
    const end = try link.receive(link.bytes.len);
    if (is_broken) try testing.expectEqual(null, end) else try testing.expectEqual(0, end.?.len);
    try testing.expectEqual(null, link.staying());
}

test "a stream ends or breaks while the receive stays" {
    for ([_]bool{ false, true }) |is_broken| {
        var link: Link = undefined;
        try link.init();
        try link.make_short();
        try link.close_peer(is_broken);
        try expect_end(&link, is_broken);
        try link.deinit();
    }
}

test "the bytes that came before the end of the stream come first" {
    for ([_]bool{ false, true }) |is_broken| {
        var link: Link = undefined;
        try link.init();
        try link.make_short();
        try link.send_whole("last");
        try link.wait_for_kept();
        try link.close_peer(is_broken);
        for (0..constants.quiet_ticks) |_| try link.tick();
        try testing.expectEqualStrings("last", (try link.receive(link.bytes.len)).?);
        try expect_end(&link, is_broken);
        try link.deinit();
    }
}

test "a connection closes while its receive stays" {
    for ([_]bool{ false, true }) |is_wanted| {
        // The end of the receive can come after the end of the close.
        for ([_]bool{ false, true }) |is_backward| {
            var link: Link = undefined;
            try link.init();
            try link.make_short();
            if (is_wanted) link.ask(.receive, .{ .receive = &link.bytes }) else try leave_bytes(&link);
            link.ask(.close, .close);
            try finish_in_order(&link, is_backward);
            try testing.expectEqual(@intFromBool(is_wanted), link.pool.failed);
            try testing.expectEqual(1, link.pool.closed);
            try link.end();
        }
    }
}

/// The buffer with these bytes goes back at the close.
fn leave_bytes(link: *Link) !void {
    try link.send_whole("left");
    try link.wait_for_kept();
}

/// Runs until the loop has nothing, and gives the driver the events then.
fn finish_in_order(link: *Link, is_backward: bool) !void {
    var events: [limits.events_per_tick_max]rotor.Event = undefined;
    var count: usize = 0;
    for (0..limits.ticks_max) |_| {
        if (link.loop.in_flight() == 0) break;
        count += try link.loop.tick(events[count..], limits.tick_ns_max);
    }
    if (is_backward) std.mem.reverse(rotor.Event, events[0..count]);
    for (events[0..count]) |event| try testing.expect(link.driver.apply(event, now));
}

test "a loop that has no buffers for the driver gives each answer its own receive" {
    var link: Link = undefined;
    try link.init();
    const first = try link.loop.reserve_buffer_group();
    for (1..rotor.constants.buffer_groups_max) |_| _ = try link.loop.reserve_buffer_group();
    for (0..constants.shared_buffers) |_| try link.expect_answer("one");
    try testing.expectEqual(null, link.staying());
    // It asks once.
    link.driver.internal.shared.group = first;
    try link.expect_answer("one");
    try testing.expectEqual(null, link.staying());
    try link.deinit();
}

test "a receive that is to stay waits in the driver while the loop is full, as each other one" {
    var link: Link = undefined;
    try link.init();
    for (0..constants.answers_before_shared) |_| try link.expect_answer("one");
    var timers: [limits.link_operations_max]rotor.Handle = undefined;
    for (&timers) |*timer| try testing.expectEqual(1, link.loop.submit(&.{.timer(0, constants.request_ns, 0)}, timer[0..1]));
    link.pool.received = null;
    link.ask(.receive, .{ .receive = &link.bytes });
    try testing.expectEqual(null, link.staying());
    for (timers) |timer| link.loop.cancel(timer);
    try link.send_whole("late");
    for (0..limits.ticks_max) |_| {
        if (link.pool.received != null) break;
        try link.tick();
    }
    try testing.expectEqual("late".len, link.pool.received);
    try link.deinit();
}

test "a connection receives by itself while the others have each shared buffer" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    try link.take_buffers();
    try link.expect_answer("three");
    try testing.expectEqual(null, link.staying());
    try link.deinit();
}
