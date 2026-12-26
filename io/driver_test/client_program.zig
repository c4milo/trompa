//! A program with one loop, the simulated servers of a test, and the clients that the test makes. It gives each event
//! of the loop to its owner, as a program with several parts does.
const std = @import("std");
const loopback = @import("loopback");
const rotor = @import("rotor");
const sim = @import("sim");
const stdx = @import("stdx");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const Program = @import("program.zig").Program;
const password = @import("program.zig").password;
const require_backend = @import("program.zig").require_backend;
const testing = std.testing;

pub const client_options: trompa_rotor.ClientOptions = .{ .statements = &.{ fixtures.Select, fixtures.SelectSlow, fixtures.Insert, fixtures.InsertTwice, fixtures.InsertStandby }, .connections = constants.client_connections, .requests = constants.client_requests, .listener = true };
/// The same, on a reactor of the test.
pub const attached_options: trompa_rotor.ClientOptions = blk: {
    var options = client_options;
    options.reactor = .attached;
    break :blk options;
};
pub const Client = trompa_rotor.Client(client_options);
/// Its pool has a connection to the primary and one to a replica.
pub const ReplicaClient = trompa_rotor.Client(.{ .statements = client_options.statements, .connections = 1, .replica_connections = 1, .requests = constants.client_requests });
pub const OtherClient = trompa_rotor.ClientWithTag(client_options, constants.other_tag);

const loop_options: rotor.Loop.Options = .{ .operations = Client.loop_operations + OtherClient.loop_operations + constants.servers_count * loopback.limits.server_operations_max + loopback.limits.name_server_operations_max };
/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
threadlocal var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;

/// A name that the name server of the test knows. No hosts file has it.
pub const server_name: []const u8 = "db.test";

pub const ClientProgram = struct {
    loop: rotor.Loop,
    events: [limits.events_per_tick_max]rotor.Event,
    server: loopback.Server,
    /// A replica of `server`, in a test that starts it. It has applied the log up to `applied`.
    replica: loopback.Server,
    has_replica: bool,
    applied: u64,
    name_server: loopback.NameServer,
    random: std.Random.DefaultCsprng,
    identity: sim.certificates.Identity,
    anchor_memory: [sim.limits.certificate_bytes_max]u8,
    anchors: [1]trompa.tls.Anchor,
    endpoints: [constants.servers_count]trompa.Endpoint,
    name_servers: [1]trompa_rotor.NameServer,
    config: trompa.Config,
    open_before: [limits.descriptors_max]bool,

    /// Starts the loop and the servers. The server has TLS and a login.
    pub fn init(self: *ClientProgram) !void {
        try require_backend();
        self.open_before = Program.open_descriptors();
        try self.loop.init(&loop_memory, &loop_options);
        self.random = .init(@splat(1));
        const crypto = stdx.crypto.init(stdx.platform.CpuFeatures.detect(), self.random.random());
        try self.identity.load(crypto, .good);
        var options: loopback.server.Options = .{ .script = fixtures.script };
        options.session.login = .{ .password = password };
        options.tls = .{ .crypto = crypto, .options = .{ .identity = &self.identity } };
        try self.server.init(&self.loop, options);
        try self.name_server.init(&self.loop, .{ .name = server_name, .ipv4 = loopback.constants.loopback_ipv4 });
        self.name_servers = .{.{ .address = constants.loopback_ipv4, .port = self.name_server.port }};
        self.endpoints[0] = .{ .host = .{ .name = server_name }, .port = self.server.port, .server_name = sim.certificates.host };
        self.has_replica = false;
        self.config = .{
            .endpoints = self.endpoints[0..1],
            .user = "app",
            .auth = .{ .scram = .{ .password = password, .iterations_min = 1 } },
            .tls = .{ .verify = .{ .anchors = try trompa.tls.read_anchors(sim.certificates.root, .web, &self.anchor_memory, &self.anchors) } },
        };
    }

    /// Starts a replica, which is the second endpoint from now on.
    pub fn start_replica(self: *ClientProgram) !void {
        var options = self.server.options;
        options.session.is_standby = true;
        options.session.applied = &self.applied;
        options.database = &self.server.database;
        options.tag = loopback.constants.replica_tag;
        self.applied = 0;
        try self.replica.init(&self.loop, options);
        self.has_replica = true;
        self.endpoints[1] = self.endpoints[0];
        self.endpoints[1].port = self.replica.port;
        self.config.endpoints = &self.endpoints;
    }

    pub fn client_options(self: *ClientProgram) trompa_rotor.InitOptions {
        return .{ .io = testing.io, .loop = &self.loop, .config = self.config, .name_servers = &self.name_servers };
    }

    /// One round of the loop. `clients` is a tuple of pointers.
    pub fn tick(self: *ClientProgram, clients: anytype) !void {
        return self.tick_for(clients, limits.tick_ns_max);
    }

    /// The same with a shorter wait, for a program that has a second loop.
    pub fn tick_for(self: *ClientProgram, clients: anytype, wait_ns: u64) !void {
        var limit: rotor.WaitLimit = .none;
        inline for (clients) |client| limit = limit.least(client.drive());
        try self.server.drive(now_ns());
        if (self.has_replica) try self.replica.drive(now_ns());
        self.loop.wait_until(limit);
        const count = try self.loop.tick(&self.events, wait_ns);
        for (self.events[0..count]) |event| try self.give(clients, event);
    }

    fn give(self: *ClientProgram, clients: anytype, event: rotor.Event) !void {
        inline for (clients) |client| if (client.apply(event)) return;
        if (try self.server.apply(event, now_ns())) return;
        if (self.has_replica and try self.replica.apply(event, now_ns())) return;
        if (try self.name_server.apply(event)) return;
        return error.Stranger;
    }

    /// Runs until the next event of one of the clients.
    pub fn next(self: *ClientProgram, clients: anytype, client: anytype) !trompa.Event {
        for (0..limits.ticks_max) |_| {
            if (client.take()) |event| return event;
            try self.tick(clients);
        }
        return error.Stuck;
    }

    /// Reads both rows of `fixtures.Select`, and then its end.
    pub fn expect_items(self: *ClientProgram, clients: anytype, client: anytype, token: u64) !void {
        const event = try self.next(clients, client);
        try testing.expectEqual(token, event.token);
        for (constants.item_ids) |id| try testing.expectEqual(id, (try event.kind.rows.next(fixtures.Select)).?.id);
        try self.expect_done(clients, client, .committed);
    }

    /// Runs until the database has the change of a statement, whatever the server has said.
    pub fn wait_for_commit(self: *ClientProgram, clients: anytype, place: usize) !void {
        for (0..limits.ticks_max) |_| {
            if (self.server.database.committed[place] > 0) return;
            try self.tick(clients);
        }
        return error.Stuck;
    }

    /// Each session ends, as when the server stops.
    pub fn end_sessions(self: *ClientProgram) void {
        for (&self.server.peers) |*peer| if (peer.descriptor != null) peer.session.crash();
    }

    pub fn expect_done(self: *ClientProgram, clients: anytype, client: anytype, outcome: trompa.Outcome) !void {
        const event = try self.next(clients, client);
        try testing.expectEqual(outcome, event.kind.done.outcome);
    }

    /// Closes the clients and stops the servers. Nothing of them is left in the loop, and each socket is closed.
    pub fn deinit(self: *ClientProgram, clients: anytype) !void {
        inline for (clients) |client| client.close();
        inline for (clients) |client| for (0..limits.ticks_max) |_| {
            if (client.closed()) break;
            try self.tick(clients);
        } else return error.Stuck;
        try self.server.stop();
        if (self.has_replica) try self.replica.stop();
        try self.name_server.stop();
        for (0..limits.ticks_max) |_| {
            if (self.loop.in_flight() == 0) break;
            try self.tick(.{});
        } else return error.Stuck;
        self.loop.deinit();
        try testing.expectEqual(self.open_before, Program.open_descriptors());
    }
};

pub fn now_ns() u64 {
    return @intCast(std.Io.Clock.awake.now(testing.io).nanoseconds);
}
