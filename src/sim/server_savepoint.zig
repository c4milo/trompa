//! What a transaction of the simulated server did and has not committed, and its savepoints. Each rule is from
//! PostgreSQL's source, src/backend/access/transam/xact.c.
const std = @import("std");
const limits = @import("limits.zig");
const run = @import("server_run.zig");
const script_module = @import("script.zig");
const server_listen = @import("server_listen.zig");
const Name = @import("server_statements.zig").Name;
const Report = script_module.Report;
const Server = @import("server.zig").Server;

/// `RequireTransactionBlock`.
const outside_a_block: Report = .{ .code = "25P01", .message = "SAVEPOINT can only be used in transaction blocks" };
/// `ReleaseSavepoint` and `RollbackToSavepoint`.
const unknown: Report = .{ .code = "3B001", .message = "savepoint does not exist" };

/// What a commit takes, and what a rollback drops.
pub const Changes = struct {
    /// The changes of each answer.
    pending: [limits.answers_max]u32 = @splat(0),
    commit_failure: ?*const Report = null,
    committed_failure: ?*const Report = null,
    standby_ns: u64 = 0,
    channels: server_listen.Pending = .{},
};

/// The savepoints of a transaction, the oldest one first. Each one keeps what the transaction did before it.
pub const Savepoints = struct {
    list: [limits.savepoints_max]Savepoint = undefined,
    count: usize = 0,

    const Savepoint = struct { name: Name, changes: Changes };

    /// The newest one with the name.
    fn place(self: *const Savepoints, name: *const Name) ?usize {
        for (0..self.count) |back| {
            const index = self.count - 1 - back;
            if (self.list[index].name.is(name.bytes[0..name.len])) return index;
        }
        return null;
    }
};

pub const Command = struct { kind: enum { define, release, go_back }, name: Name };

/// The command of `sql`, or null when it is another one.
pub fn command_of(sql: []const u8) ?Command {
    if (server_listen.name_behind(sql, "SAVEPOINT ")) |name| return .{ .kind = .define, .name = name };
    if (server_listen.name_behind(sql, "RELEASE SAVEPOINT ")) |name| return .{ .kind = .release, .name = name };
    if (server_listen.name_behind(sql, "ROLLBACK TO SAVEPOINT ")) |name| return .{ .kind = .go_back, .name = name };
    return null;
}

pub fn execute(server: *Server, command: *const Command, place: run.Place, now_ns: u64) void {
    const work = &server.work;
    const savepoints = &server.savepoints;
    if (work.transaction == .implicit) return run.fail(server, &outside_a_block);
    if (command.kind == .define) {
        savepoints.list[savepoints.count] = .{ .name = command.name, .changes = work.changes };
        savepoints.count += 1;
        return run.complete(server, "SAVEPOINT", place, now_ns);
    }
    const index = savepoints.place(&command.name) orelse return run.fail(server, &unknown);
    if (command.kind == .release) {
        savepoints.count = index;
        return run.complete(server, "RELEASE", place, now_ns);
    }
    // The savepoint stays, and the transaction goes on from it.
    savepoints.count = index + 1;
    work.changes = savepoints.list[index].changes;
    work.transaction = .block;
    run.complete(server, "ROLLBACK", place, now_ns);
}
