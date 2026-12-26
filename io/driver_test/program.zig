//! A program with one loop: the servers of a test, a pool, and the driver that runs it. It has the clock and the
//! random source of the machine, so a test waits for what happens and not for a time.
const std = @import("std");
const cocuyo = @import("cocuyo");
const loopback = @import("loopback");
const rotor = @import("rotor");
const settings = @import("settings");
const sim = @import("sim");
const stdx = @import("stdx");
const trompa = @import("trompa");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const testing = std.testing;

const loop_options: rotor.Loop.Options = .{ .operations = limits.operations_max };

/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
threadlocal var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;

pub const password = "pencil";

pub const Options = struct {
    /// Whether the endpoint is a name, and not an address.
    has_name: bool = false,
    name: []const u8 = sim.certificates.host,
    names: loopback.name_server.Options = .{ .name = sim.certificates.host, .ipv4 = loopback.constants.loopback_ipv4 },
    /// Whether the server is on IPv6.
    is_ipv6: bool = false,
    /// Where the server has its Unix socket, in place of an address.
    socket_directory: ?[]const u8 = null,
    /// Whether the connections have TLS and a login. A Unix socket has the login alone.
    is_secure: bool = false,
};

/// Makes rotor run the backend that this test program is for. A test skips on a machine that cannot run it.
pub fn require_backend() !void {
    rotor.require_backend(@field(rotor.Backend, settings.backend)) catch |err| return switch (err) {
        error.Unsupported => error.SkipZigTest,
        error.OtherBackendChosen => err,
    };
}

pub const Program = struct {
    loop: rotor.Loop,
    events: [limits.events_per_tick_max]rotor.Event,
    crypto: stdx.crypto.Context,
    server: loopback.Server,
    name_server: loopback.NameServer,
    name_servers: [1]cocuyo.Server,
    identity: sim.certificates.Identity,
    anchor_memory: [sim.limits.certificate_bytes_max]u8,
    anchors: [1]trompa.tls.Anchor,
    endpoints: [1]trompa.Endpoint,
    config: trompa.Config,
    resolver: fixtures.Resolver,
    pool: fixtures.Pool,
    driver: fixtures.Driver,
    /// The events of the loop that were of no part of the program.
    strangers: usize,
    /// Which descriptors are open before the program starts. The test process can have some of its parent.
    open_before: [limits.descriptors_max]bool,

    /// Starts each part where it lies. The test skips on a machine that cannot run the backend.
    pub fn init(self: *Program, options: Options) !void {
        try require_backend();
        self.strangers = 0;
        self.open_before = open_descriptors();
        self.crypto = stdx.crypto.init(stdx.platform.CpuFeatures.detect(), .{ .ptr = self, .fillFn = fill });
        try self.loop.init(&loop_memory, &loop_options);
        var server_options: loopback.server.Options = .{ .script = fixtures.script };
        if (options.is_ipv6) server_options.address = .ipv6(loopback.constants.loopback_ipv6, 0, 0);
        if (options.is_secure) {
            try self.identity.load(self.crypto, .good);
            server_options.session.login = .{ .password = password };
            if (options.socket_directory == null) server_options.tls = .{ .crypto = self.crypto, .options = .{ .identity = &self.identity } };
        }
        var path: [trompa.UnixSocket.path_bytes_max]u8 = undefined;
        if (options.socket_directory) |directory| {
            const socket: trompa.UnixSocket = .{ .directory = directory, .port = constants.unix_port };
            server_options.unix_path = try socket.write_path(&path);
        }
        try self.server.init(&self.loop, server_options);
        try self.name_server.init(&self.loop, options.names);
        try self.init_pool(&options);
        const names: cocuyo.Config = .{ .servers = &self.name_servers, .search = &.{} };
        self.name_servers = .{.{ .endpoint = .{ .address = .from_v4(loopback.constants.loopback_ipv4), .port = self.name_server.port } }};
        try self.resolver.init(&self.loop, &names, null, self.crypto.random.int(u64), self.now().monotonic_ns);
        if (options.has_name) return self.driver.init_with_resolver(&self.pool, &self.loop, &self.resolver);
        try self.driver.init(&self.pool, &self.loop);
    }

    fn init_pool(self: *Program, options: *const Options) !void {
        self.endpoints = .{.{ .host = .{ .name = options.name }, .port = self.server.port, .server_name = sim.certificates.host }};
        if (!options.has_name) self.endpoints[0].host = .{ .address = if (options.is_ipv6) constants.loopback_ipv6 else constants.loopback_ipv4 };
        if (options.socket_directory) |directory| self.endpoints = .{.{ .host = .{ .socket_directory = directory }, .port = constants.unix_port }};
        self.config = .{ .endpoints = &self.endpoints, .user = "app", .auth = .trust, .tls = .cleartext };
        if (options.is_secure) {
            _ = try trompa.tls.read_anchors(sim.certificates.root, .web, &self.anchor_memory, &self.anchors);
            self.config.auth = .{ .scram = .{ .password = password, .iterations_min = 1 } };
            self.config.tls = .{ .verify = .{ .anchors = &self.anchors } };
        }
        try self.pool.init(&self.config, self.crypto);
    }

    fn fill(_: *anyopaque, bytes: []u8) void {
        testing.io.randomSecure(bytes) catch |err| std.debug.panic("no entropy: {t}", .{err});
    }

    pub fn now(self: *const Program) trompa.Now {
        _ = self;
        return .{
            .monotonic_ns = @intCast(std.Io.Clock.awake.now(testing.io).nanoseconds),
            .unix_seconds = @intCast(std.Io.Clock.real.now(testing.io).toSeconds()),
        };
    }

    /// One round of the loop.
    pub fn tick(self: *Program) !void {
        self.driver.drive(self.now());
        try self.server.drive(self.now().monotonic_ns);
        try self.tick_once(self.driver.limit());
    }

    fn tick_once(self: *Program, limit: rotor.WaitLimit) !void {
        self.loop.wait_until(limit);
        const count = try self.loop.tick(&self.events, limits.tick_ns_max);
        for (self.events[0..count]) |event| {
            if (self.driver.apply(event, self.now())) continue;
            if (try self.server.apply(event, self.now().monotonic_ns)) continue;
            if (try self.name_server.apply(event)) continue;
            // A driver without a resolver leaves its events.
            if (self.resolver.apply(event, self.now().monotonic_ns)) continue;
            self.strangers += 1;
        }
    }

    /// Submits a request with a deadline that a test does not reach.
    pub fn submit(self: *Program, comptime S: type, parameters: S.Parameters) !trompa.Handle {
        const now_ns = self.now().monotonic_ns;
        return self.pool.submit(S, parameters, &.{ .deadline_ns = now_ns + constants.request_ns }, now_ns);
    }

    /// Reads both rows of `fixtures.Select`, and then its end.
    pub fn expect_items(self: *Program, handle: trompa.Handle) !void {
        const event = try self.next();
        try testing.expectEqual(handle, event.handle);
        for (constants.item_ids) |id| try testing.expectEqual(id, (try event.kind.rows.next(fixtures.Select)).?.id);
        try testing.expectEqual(null, try event.kind.rows.next(fixtures.Select));
        const last = try self.next();
        try testing.expectEqual(handle, last.handle);
        try testing.expectEqual(trompa.Outcome.committed, last.kind.done.outcome);
    }

    /// Runs until the next event of the pool.
    pub fn next(self: *Program) !trompa.Event {
        for (0..limits.ticks_max) |_| {
            if (self.pool.take()) |event| return event;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Runs until the pool has this many connections that are ready.
    pub fn wait_for_connections(self: *Program, count: usize) !void {
        for (0..limits.ticks_max) |_| {
            const status = self.pool.status();
            if (status.idle + status.busy == count) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Runs until the server has taken this many connections, those that ended included.
    pub fn wait_for_accepted(self: *Program, count: u32) !void {
        for (0..limits.ticks_max) |_| {
            if (self.server.connections == count) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Closes the pool, and runs until the server has read this many Terminates. The pool can be done before the server
    /// reads its last bytes.
    pub fn close_with_terminates(self: *Program, count: usize) !void {
        try self.close_pool();
        for (0..limits.ticks_max) |_| {
            if (self.server.terminate_count == count) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Runs until a connection could not start.
    pub fn wait_for_failure(self: *Program) !trompa.ConnectFailure {
        for (0..limits.ticks_max) |_| {
            if (self.pool.status().last_failure) |failure| return failure;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Runs until the database has the change of a statement, whatever the server has said.
    pub fn wait_for_commit(self: *Program, place: usize) !void {
        for (0..limits.ticks_max) |_| {
            if (self.server.database.committed[place] > 0) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Closes the pool and stops the servers. Nothing of them is left in the loop, and each socket is closed.
    pub fn deinit(self: *Program) !void {
        try self.close_pool();
        self.resolver.deinit();
        try self.server.stop();
        try self.name_server.stop();
        try self.drain();
        try testing.expect(self.server.has_stopped() and self.name_server.has_stopped());
        self.resolver.close();
        self.loop.deinit();
        try testing.expectEqual(0, self.strangers);
        try testing.expectEqual(self.open_before, open_descriptors());
    }

    pub fn open_descriptors() [limits.descriptors_max]bool {
        var are_open: [limits.descriptors_max]bool = undefined;
        for (&are_open, 0..) |*is_open, number| {
            const answer = std.posix.system.fcntl(@as(rotor.Descriptor, @intCast(number)), std.posix.F.GETFD, @as(usize, 0));
            is_open.* = std.posix.errno(answer) == .SUCCESS;
        }
        return are_open;
    }

    fn close_pool(self: *Program) !void {
        self.pool.close(self.now().monotonic_ns);
        for (0..limits.ticks_max) |_| {
            while (self.pool.take()) |_| {}
            if (self.pool.closed()) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Runs until the loop has nothing. The driver has no operation left, so it starts none.
    fn drain(self: *Program) !void {
        for (0..limits.ticks_max) |_| {
            if (self.loop.in_flight() == 0) return;
            try self.tick_once(.at(self.loop.now_ns() + limits.tick_ns_max));
        }
        return error.Stuck;
    }
};
