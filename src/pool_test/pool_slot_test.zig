//! A pool makes a slot for a first copy, and replicates from there (docs/design.md §4, "A first copy").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const replication_fixtures = @import("connection_test").replication_fixtures;
const Bench = pool_bench.Bench(replicating);
const Copy = replication_fixtures.Copy;
const Handle = pool_module.Handle;
const Log = sim.replication_log.Log;
const second_ns = pool_bench.second_ns;
const transactions = replication_fixtures.transactions;

/// The pool knows no table.
const replicating: pool_module.Options = options: {
    var found = fixtures.replicating;
    found.replicated = &.{};
    found.replicates_any_table = true;
    break :options found;
};
const wait_ns: u64 = fixtures.minute_ns;

fn init(bench: *Bench) !void {
    try bench.init(&fixtures.config);
    bench.record.program.described = .{};
    bench.network.database.log.publication = "items";
}

fn make_slot(bench: *Bench) !Handle {
    const now_ns = bench.network.now_ns;
    return bench.pool.make_slot(&.{ .slot = "copy", .publication = "items", .deadline_ns = now_ns + wait_ns }, now_ns);
}

fn replicate(bench: *Bench, after: ?pool_module.Position) !Handle {
    return bench.pool.replicate(&.{ .slot = "copy", .publication = "items", .after = after }, bench.network.now_ns);
}

test "a program copies the tables at the place of the slot, and then gets each later change once" {
    var bench: Bench = undefined;
    try init(&bench);
    const log = &bench.network.database.log;
    for (0..2) |_| log.commit(transactions[log.transaction_count]);
    const handle = try make_slot(&bench);
    try bench.run_for(0);
    const position = bench.record.slot_made orelse return error.NoSlot;
    try testing.expectEqual(log.end, @intFromEnum(position));
    try testing.expectEqualStrings(sim.snapshot_name, bench.record.snapshot[0..bench.record.snapshot_len]);
    // The snapshot has these two. What commits while the program copies comes later.
    bench.record.program.stored = Copy.after(2).*;
    bench.record.program.position = position;
    log.commit(transactions[2]);
    try testing.expectError(error.AlreadyReplicating, replicate(&bench, position));
    try testing.expectError(error.UnknownPosition, bench.pool.confirm(handle, position));
    try bench.run_for(2 * wait_ns);
    const status = bench.pool.status().replication.?;
    try testing.expect(!status.is_replicating and status.kept_bytes == 0);
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .canceled, .outcome = .committed }});
    _ = try replicate(&bench, position);
    try bench.run_for(second_ns);
    log.commit(transactions[3]);
    try bench.run_for(second_ns);
    try testing.expectEqual(2, bench.record.program.stored_count);
    try testing.expectEqual(0, bench.record.program.repeated);
    try testing.expectEqualDeep(Copy.after(4).*, bench.record.program.stored);
    try testing.expectEqual(log.end, log.slot.?.confirmed);
    try bench.finish(0);
}

test "a slot waits for the transactions before it, until its deadline" {
    for ([_]u64{ wait_ns / 2, 2 * wait_ns }) |ready_ns| {
        var bench: Bench = undefined;
        try init(&bench);
        bench.network.database.log.slot_ready_ns = ready_ns;
        const handle = try make_slot(&bench);
        try testing.expect(wait_ns / 2 > fixtures.config.startup_ns);
        try bench.run_for(wait_ns / 2 - second_ns);
        try testing.expect(bench.record.slot_made == null and bench.record.finals_count == 0);
        try bench.run_for(wait_ns);
        if (ready_ns < wait_ns) {
            try testing.expect(bench.record.slot_made != null and bench.record.finals_count == 0);
        } else {
            // The server can make it after the client is gone.
            try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .unknown }});
        }
        try testing.expectEqual(2 + 1, bench.sessions_started());
        try bench.finish(0);
    }
}

test "a slot whose snapshot is lost is not made again" {
    var bench: Bench = undefined;
    try init(&bench);
    const handle = try make_slot(&bench);
    try bench.run_for(0);
    bench.network.crash();
    try bench.run_for(5 * second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .connection, .outcome = .committed }});
    try testing.expect(bench.network.database.log.slot != null);
    try bench.finish(0);
}

test "a slot is asked for again while the server could not learn of it" {
    var bench: Bench = undefined;
    try init(&bench);
    bench.network.hosts[0].kind = .down;
    _ = try make_slot(&bench);
    try bench.run_for(5 * second_ns);
    try testing.expectEqual(.connect, bench.pool.status().replication.?.last_failure.?.cause);
    bench.network.hosts[0].kind = .up;
    try bench.run_for(5 * second_ns);
    try testing.expect(bench.record.slot_made != null and bench.record.finals_count == 0);
    try bench.finish(0);
}

const Refusal = struct {
    change: *const fn (log: *Log) void,
    cause: core.Cause,
    code: ?core.SqlState = null,

    fn take_limit(log: *Log) void {
        log.limit_megabytes = -1;
    }

    fn take_publication(log: *Log) void {
        log.publication = null;
    }

    fn take_name(log: *Log) void {
        log.slot = .{ .name = "copy", .confirmed = 1 };
    }
};

const refusals = [_]Refusal{
    .{ .change = Refusal.take_limit, .cause = .unlimited_log },
    .{ .change = Refusal.take_publication, .cause = .no_publication },
    .{ .change = Refusal.take_name, .cause = .server, .code = .duplicate_object },
};

test "a slot that the server cannot make has its reason" {
    for (refusals, 0..) |refusal, index| {
        errdefer std.debug.print("refusal {d}\n", .{index});
        var bench: Bench = undefined;
        try init(&bench);
        refusal.change(&bench.network.database.log);
        const handle = try make_slot(&bench);
        try bench.run_for(second_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = refusal.cause, .outcome = .not_committed }});
        try testing.expectEqual(refusal.code, bench.record.failure_code);
        try bench.finish(0);
    }
}
