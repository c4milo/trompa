//! The replication of a random program: when it starts and ends, what the program confirms, and what must be true of it
//! (docs/design.md §4, "Logical replication").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const sim = @import("sim");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const log_check = @import("log_check.zig");
const replication_fixtures = @import("connection_test").replication_fixtures;
const Draw = @import("draw.zig").Draw;
const Handle = pool_module.Handle;
const Log = sim.replication_log.Log;
const RandomPool = @import("random_pool.zig").RandomPool;
const transactions = replication_fixtures.transactions;

const Action = enum { commit, grow, replicate, cancel, confirm, lose_slot, wait };
/// How often a program does each thing.
const actions = [_]Action{ .commit, .commit, .grow, .replicate, .replicate, .cancel, .confirm, .confirm, .confirm, .lose_slot } ++ [_]Action{.wait} ** constants.some;

pub const RandomReplication = struct {
    /// It outlives each replication, as a program that starts again does.
    program: replication_fixtures.Program = .{},
    /// The one that goes on, and whether the program ended it.
    handle: Handle = .none,
    token: u64 = 0,
    is_canceled: bool = false,
    /// The last commit that the program has stored and not confirmed.
    unconfirmed: ?pool_module.Position = null,
    /// Whether the server dropped the log of the slot. Nothing else ends a replication.
    is_slot_lost: bool = false,

    pub fn serve(log: *Log) void {
        log.slot = .{ .name = "search", .confirmed = 1 };
        log.publication = "items";
    }

    /// One thing that the program or its server does.
    pub fn act(self: *RandomReplication, pool: *RandomPool, log: *Log, draw: *Draw, now_ns: u64) !void {
        switch (actions[draw.below(actions.len)]) {
            .commit => if (log.transaction_count < transactions.len) log.commit(transactions[log.transaction_count]),
            .grow => log.grow(draw.below(limits.grown_bytes_max)),
            .replicate => try self.replicate(pool, now_ns),
            .cancel => if (draw.once_in(constants.few) and self.handle != .none) {
                try testing.expectEqual(!self.is_canceled, pool.cancel(self.handle, now_ns));
                self.is_canceled = true;
            },
            .confirm => try self.confirm(pool),
            .lose_slot => if (draw.once_in(constants.some)) {
                self.is_slot_lost = true;
                log.slot.?.is_lost = true;
            },
            .wait => {},
        }
    }

    fn replicate(self: *RandomReplication, pool: *RandomPool, now_ns: u64) !void {
        const options: pool_module.ReplicateOptions = .{ .slot = "search", .publication = "items", .after = self.program.position, .token = now_ns };
        self.handle = pool.replicate(&options, now_ns) catch |err| switch (err) {
            error.AlreadyReplicating => return testing.expect(self.handle != .none),
            error.QueueFull => return testing.expect(pool.state().unused.is_empty()),
            else => return err,
        };
        self.token = now_ns;
        self.is_canceled = false;
        self.unconfirmed = null;
    }

    pub fn confirm(self: *RandomReplication, pool: *RandomPool) !void {
        const position = self.unconfirmed orelse return;
        self.unconfirmed = null;
        try pool.confirm(self.handle, position);
    }

    /// Takes an event of the replication. Its slices are still valid.
    pub fn take(self: *RandomReplication, event: *const pool_module.Event, log: *const Log, now_ns: u64) !void {
        try testing.expectEqual(self.token, event.token);
        try log_check.check_span(&event.kind, now_ns);
        try self.check(log);
        switch (event.kind) {
            .replicating => {
                try testing.expect(!self.is_canceled);
                self.program.start_session();
            },
            .change => |change| {
                try testing.expect(!self.is_canceled);
                if (try self.program.take(change)) |position| self.unconfirmed = position;
            },
            .failed => |*failed| {
                self.handle = .none;
                try self.check_end(failed);
            },
            else => return error.UnexpectedEvent,
        }
    }

    fn check_end(self: *const RandomReplication, failed: *const pool_module.Failure) !void {
        try testing.expect(failed.outcome == .not_committed and failed.table == null);
        switch (failed.cause) {
            .canceled => try testing.expect(self.is_canceled),
            .closed => {},
            .slot_lost => try testing.expect(self.is_slot_lost),
            // The server lost it between the question of the pool and the start.
            .server => try testing.expect(self.is_slot_lost and failed.server.?.sqlstate == .object_not_in_prerequisite_state),
            else => return error.EndedForNoReason,
        }
    }

    /// The program has each transaction once, and the server keeps those that it has not.
    pub fn check(self: *const RandomReplication, log: *const Log) !void {
        const count = self.program.stored_count;
        try testing.expectEqualDeep(replication_fixtures.Copy.after(count).*, self.program.stored);
        if (count < log.transaction_count) try testing.expect(log.slot.?.confirmed <= log.transactions[count].commit);
    }

    /// Whether nothing is on its way: the program has the whole log, and the server can drop it.
    pub fn is_settled(self: *const RandomReplication, log: *const Log) bool {
        if (self.handle == .none or self.is_slot_lost) return true;
        return self.program.stored_count == log.transaction_count and log.slot.?.confirmed == log.end;
    }
};
