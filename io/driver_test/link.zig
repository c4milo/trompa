//! One connection of the driver over a pool that asks for what a test says. The other end is a socket of the test.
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
pub const now: trompa.Now = .{ .monotonic_ns = 0, .unix_seconds = 0 };

pub const Link = struct {
    loop: rotor.Loop,
    pool: ScriptedPool,
    driver: *Driver,
    peer: ?rotor.Descriptor,
    /// Whether the test has taken each shared buffer.
    has_buffers: bool,
    bytes: [limits.link_bytes_max]u8,

    pub fn init(self: *Link) !void {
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

    pub fn ask(self: *Link, kind: @FieldType(trompa.OperationId, "kind"), operation: @FieldType(trompa.Operation, "kind")) void {
        self.pool.operations = &.{.{ .id = .{ .connection = 0, .kind = kind }, .kind = operation }};
        self.driver.drive(now);
    }

    /// One round of the loop.
    pub fn tick(self: *Link) !void {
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
    pub fn take_buffers(self: *Link) !void {
        const group = self.driver.internal.shared.group.?;
        try testing.expectEqual(1, self.loop.submit(&.{.receive_group(0, self.peer.?, group)}, &.{}));
        for (0..limits.ticks_max) |_| {
            if (self.has_buffers) return;
            self.ask(.send, .{ .send = "x" });
            try self.tick();
        }
        return error.Stuck;
    }

    /// Asks for bytes, and runs until some are there. Null says that the receive failed.
    pub fn receive(self: *Link, bytes_max: usize) !?[]const u8 {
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
    pub fn send(self: *Link, bytes: []const u8) !usize {
        const answer = std.posix.system.write(self.peer.?, bytes.ptr, bytes.len);
        return switch (std.posix.errno(answer)) {
            .SUCCESS => @intCast(answer),
            .AGAIN => 0,
            else => error.PeerFailed,
        };
    }

    /// Takes what has come to the other end.
    pub fn read(self: *Link, bytes: []u8) !usize {
        const answer = std.posix.system.recvfrom(self.peer.?, bytes.ptr, bytes.len, std.posix.system.MSG.DONTWAIT, null, null);
        return switch (std.posix.errno(answer)) {
            .SUCCESS => @intCast(answer),
            .AGAIN => 0,
            else => error.PeerFailed,
        };
    }

    pub fn send_whole(self: *Link, text: []const u8) !void {
        try testing.expectEqual(text.len, try self.send(text));
    }

    pub fn expect_answer(self: *Link, text: []const u8) !void {
        try self.send_whole(text);
        try testing.expectEqualStrings(text, (try self.receive(self.bytes.len)).?);
    }

    /// Has short answers until the receive of the connection stays in the loop.
    pub fn make_short(self: *Link) !void {
        for (0..constants.answers_before_shared) |_| {
            try testing.expectEqual(null, self.staying());
            try self.expect_answer("one");
        }
        try self.expect_answer("two");
        try testing.expect(self.staying() != null);
    }

    pub fn staying(self: *const Link) ?rotor.Handle {
        return self.driver.internal.sockets[0].receiving.staying;
    }

    /// Runs until the connection has bytes that the pool did not ask for.
    pub fn wait_for_kept(self: *Link) !void {
        for (0..limits.ticks_max) |_| {
            if (self.driver.internal.sockets[0].receiving.first_kept != null) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Ends the stream. A peer that breaks it drops what it has, so the kernel resets the connection.
    pub fn close_peer(self: *Link, is_broken: bool) !void {
        const now_and_never: std.posix.linger = .{ .onoff = 1, .linger = 0 };
        if (is_broken) try std.posix.setsockopt(self.peer.?, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&now_and_never));
        rotor.sync.close_now(self.peer.?);
        self.peer = null;
    }

    /// Closes the connection. Then the loop has nothing of the driver.
    pub fn deinit(self: *Link) !void {
        self.ask(.close, .close);
        for (0..limits.ticks_max) |_| {
            if (self.pool.closed_count == 1 and self.loop.in_flight() == 0) break;
            try self.tick();
        } else return error.Stuck;
        try self.end();
    }

    /// The loop has nothing of a driver whose connections have ended.
    pub fn end(self: *Link) !void {
        try testing.expect(!self.driver.internal.shared.is_provided);
        if (self.peer) |peer| rotor.sync.close_now(peer);
        self.loop.deinit();
    }
};
