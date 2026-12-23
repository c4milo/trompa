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
        /// The rows that the program read in this round.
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

        /// Runs until `finals` requests have ended well. `read` reads the rows of an event, and counts them.
        pub fn finish(self: *Self, finals: usize, read: *const fn (*pool_module.Rows) usize) void {
            var left = finals;
            for (0..limits.turns_max) |_| {
                turn(self);
                left -= take_events(self, read);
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
        .resolve, .close => unreachable,
    }
}

/// Returns how many requests ended.
fn take_events(link: anytype, read: *const fn (*pool_module.Rows) usize) usize {
    var ended: usize = 0;
    for (0..limits.events_max) |_| {
        const event = link.pool.take() orelse return ended;
        switch (event.kind) {
            .rows => |rows| link.rows += read(rows),
            .done => ended += 1,
            .failed, .copy_writable, .copy_data, .listening, .notification, .credential_wanted => unreachable,
        }
    }
    unreachable;
}
