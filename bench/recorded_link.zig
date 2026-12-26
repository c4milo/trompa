//! A pool joined to the servers of a benchmark. Each operation ends at once.
const std = @import("std");
const pool_module = @import("pool");
const sim = @import("sim");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const recorded_servers = @import("recorded_servers.zig");

const now: pool_module.Now = .{ .monotonic_ns = recorded_servers.now_ns, .unix_seconds = sim.certificates.valid_at };

/// What each request of a benchmark asks for.
pub const request: pool_module.RequestOptions = .{ .deadline_ns = constants.deadline_ns };

/// The servers of the cases that hold no login: no TLS, and no password.
pub const trusted: pool_module.Config = .{ .endpoints = &endpoints, .user = "app", .auth = .trust, .tls = .cleartext };
const endpoints = [_]pool_module.Endpoint{.{ .host = .{ .address = .{ .family = .ipv4, .bytes = @splat(0) } } }};

/// What a case does with the events of its requests.
pub const Handlers = struct {
    /// Reads the rows of an event, and returns their count.
    read: *const fn (*pool_module.Rows) usize = read_none,
    /// Gives the next rows of a load, of which it has given a number, and returns how many it gave.
    give: *const fn (*pool_module.CopyWriter, given: usize) usize = give_none,

    fn read_none(_: *pool_module.Rows) usize {
        unreachable;
    }

    fn give_none(_: *pool_module.CopyWriter, _: usize) usize {
        unreachable;
    }
};

pub fn RecordedLink(comptime options: pool_module.Options) type {
    return struct {
        const Self = @This();
        const Pool = pool_module.Pool(options);
        const connections_count = options.connections;

        pool: Pool,
        entropy: sim.random.Counter,
        operations: [Pool.operations_max]pool_module.Operation,
        /// Where each connection wants the next bytes.
        receives: [Pool.sockets_max]?[]u8,
        servers: recorded_servers.Servers,
        /// The rows that the program read or gave in this round.
        rows: usize,

        /// Makes the pool, which has no connection yet.
        pub fn init(self: *Self, config: *const pool_module.Config) void {
            self.entropy = .{};
            self.receives = @splat(null);
            self.start_round();
            self.pool.init(config, self.entropy.context()) catch unreachable;
        }

        pub fn start_round(self: *Self) void {
            self.rows = 0;
            self.servers.start_round();
        }

        /// Runs until each connection is idle.
        pub fn connect(self: *Self) void {
            for (0..limits.turns_max) |_| {
                if (self.pool.status().idle == connections_count) return;
                turn(self);
            }
            unreachable;
        }

        /// Runs until `finals` requests have ended well.
        pub fn finish(self: *Self, finals: usize, handlers: *const Handlers) void {
            var left = finals;
            for (0..limits.turns_max) |_| {
                turn(self);
                left -= take_events(self, handlers);
                // The last turn asks for the next bytes, so the next round finds the same state.
                if (left == 0 and self.receives[0] != null) return;
            }
            unreachable;
        }
    };
}

/// One turn of a program's loop: it starts what the pool needs, and it gives the pool what has come.
fn turn(link: anytype) void {
    const count = link.pool.turn(now, &link.operations);
    for (link.operations[0..count]) |*operation| start(link, operation);
    for (&link.receives, 0..) |*receive, connection| {
        const buffer = receive.* orelse continue;
        const bytes = link.servers.next_bytes(connection, buffer.len) orelse continue;
        @memcpy(buffer[0..bytes.len], bytes);
        receive.* = null;
        link.pool.complete(.{ .connection = @intCast(connection), .kind = .receive }, &.{ .received = bytes.len }, now);
    }
}

fn start(link: anytype, operation: *const pool_module.Operation) void {
    switch (operation.kind) {
        .connect => link.pool.complete(operation.id, &.connected, now),
        .receive => |buffer| link.receives[operation.id.connection] = buffer,
        .send => |bytes| {
            link.servers.receive(operation.id.connection, bytes);
            link.pool.complete(operation.id, &.{ .sent = bytes.len }, now);
        },
        // The endpoints are addresses, and no connection ends.
        .resolve, .connect_unix, .close => unreachable,
    }
}

/// Returns how many requests ended.
fn take_events(link: anytype, handlers: *const Handlers) usize {
    var ended: usize = 0;
    for (0..limits.events_max) |_| {
        const event = link.pool.take() orelse return ended;
        switch (event.kind) {
            .rows => |rows| link.rows += handlers.read(rows),
            .copy_writable => |writer| link.rows += handlers.give(writer, link.rows),
            .done => ended += 1,
            .failed, .copy_data, .listening, .notification, .credential_wanted, .replicating, .slot_made, .change => unreachable,
        }
    }
    unreachable;
}
