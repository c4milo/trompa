//! Reads that must see an earlier write, and the positions that they need (docs/design.md §9, "Reads after a write").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.replicated);
const Cause = core.Cause;
const Handle = pool_module.Handle;
const Insert = fixtures.Insert;
const InsertNext = fixtures.InsertNext;
const InsertStandby = fixtures.InsertStandby;
const InsertTwice = fixtures.InsertTwice;
const Position = pool_module.Position;
const RequestOptions = pool_module.RequestOptions;
const Select = fixtures.Select;
const SelectPlace = fixtures.SelectPlace;
const SelectSlow = fixtures.SelectSlow;
const second_ns = pool_bench.second_ns;

/// A place that no server comes to.
const never_reached: Position = @enumFromInt(std.math.maxInt(u64));

/// The primary is the first endpoint, and the others are replicas.
fn init(bench: *Bench) !void {
    var config = fixtures.config;
    config.endpoints = &fixtures.endpoints;
    try bench.init(&config);
    for (bench.network.hosts[1..]) |*host| host.options.is_standby = true;
}

fn start(bench: *Bench) !void {
    try init(bench);
    try bench.run_for(second_ns);
    try testing.expectEqual(fixtures.replicated.replica_connections, bench.pool.status().replicas.idle);
}

/// Each replica has applied the log up to this place.
fn apply(bench: *Bench, place: u64) void {
    for (bench.network.hosts[1..]) |*host| host.applied = place;
}

fn after(bench: *const Bench, position: ?Position) RequestOptions {
    return .{ .deadline_ns = bench.network.now_ns + second_ns, .server = .replica, .after = position };
}

fn with_position(bench: *const Bench) RequestOptions {
    return .{ .deadline_ns = bench.network.now_ns + second_ns, .wants_position = true };
}

/// A write that commits, and the place behind it.
fn write(bench: *Bench, comptime S: type) !Position {
    const handle = try bench.pool.submit(S, .{ .id = 1 }, &with_position(bench), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    return bench.record.position.?;
}

/// One read after `position` ends well. This server has it, and it sees the log up to `place`.
fn expect_read(bench: *Bench, position: ?Position, server: pool_module.ServerRole, place: i64) !void {
    const handle = try bench.pool.submit(SelectPlace, .{}, &after(bench, position), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(server, bench.record.server);
    try testing.expectEqual(place, bench.record.place);
    try testing.expectEqual(null, bench.record.position);
}

test "a read after a write goes to a replica that has the write, and else to the primary" {
    var bench: Bench = undefined;
    try start(&bench);
    apply(&bench, 1);
    const first = try write(&bench, Insert);
    try testing.expectEqual(2, @intFromEnum(first));
    const second = try write(&bench, InsertNext);
    try testing.expectEqual(3, @intFromEnum(second));
    // A read that names no position takes what the replica has.
    try expect_read(&bench, null, .replica, 1);
    try expect_read(&bench, first, .primary, 3);
    apply(&bench, 2);
    try expect_read(&bench, first, .replica, 2);
    try expect_read(&bench, second, .primary, 3);
    // The primary has each change, so it is not asked.
    const handle = try bench.pool.submit(SelectPlace, .{}, &.{ .deadline_ns = bench.network.now_ns + second_ns, .after = never_reached }, bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(3, bench.record.place);
    try bench.finish(0);
}

test "the rows of a replica that is behind never come to the program" {
    var bench: Bench = undefined;
    try start(&bench);
    apply(&bench, 1);
    const position = try write(&bench, Insert);
    const now_ns = bench.network.now_ns;
    _ = try bench.pool.submit(Select, .{}, &after(&bench, position), now_ns);
    _ = try bench.pool.submit_batch(.{ .{ Select, .{} }, .{ SelectPlace, .{} } }, &after(&bench, position), now_ns);
    _ = try bench.pool.submit_dynamic("SELECT items", &.{}, &after(&bench, position), now_ns);
    try bench.run_for(0);
    try testing.expectEqual(3, bench.record.finals_count);
    for (bench.record.finals[0..3]) |*final| try testing.expect(final.cause == null and final.outcome == .committed);
    bench.record.finals_count = 0;
    try testing.expectEqual(3 * fixtures.rows_count, bench.record.rows_count);
    try testing.expectEqual(2, bench.record.place);
    try bench.finish(0);
}

test "a request that must see a write stays in the order of the requests, with a connection each" {
    var bench: Bench = undefined;
    try start(&bench);
    apply(&bench, 1);
    const position = try write(&bench, Insert);
    // The primary is busy, so what a replica cannot answer waits at the front.
    const busy = try bench.submit(fixtures.InsertSlow, .{ .id = 1 }, 2 * fixtures.slow_ns);
    try bench.run_for(0);
    const last = try bench.submit(Select, .{}, 2 * fixtures.slow_ns);
    var options = after(&bench, position);
    options.deadline_ns += 2 * fixtures.slow_ns;
    const first = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    try bench.run_for(fixtures.slow_ns);
    try bench.expect_finals(&.{ .{ .handle = busy, .outcome = .committed }, .{ .handle = first, .outcome = .committed }, .{ .handle = last, .outcome = .committed } });
    try bench.finish(0);
}

test "a write on a replica that is behind fails there, as on one that is not" {
    var bench: Bench = undefined;
    try start(&bench);
    const position = try write(&bench, Insert);
    for ([_]u64{ 1, 2 }) |place| {
        apply(&bench, place);
        const handle = try bench.pool.submit(InsertNext, .{ .id = 1 }, &after(&bench, position), bench.network.now_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = .server, .outcome = .not_committed }});
        try testing.expectEqual(.replica, bench.record.server);
    }
    try bench.expect_committed(&.{ 1, 0 });
    try bench.finish(0);
}

test "a commit gives the position, and a transaction on a replica sees it" {
    var bench: Bench = undefined;
    try start(&bench);
    apply(&bench, 1);
    const writer = try bench.begin(second_ns);
    _ = try bench.submit_in(writer, Insert, .{ .id = 1 }, second_ns);
    const end = try bench.pool.commit(writer, &with_position(&bench), bench.network.now_ns);
    try bench.run_for(0);
    try testing.expectEqual(pool_bench.Final{ .handle = end, .outcome = .committed }, bench.record.finals[1]);
    bench.record.finals_count = 0;
    const position = bench.record.position.?;
    for ([_]pool_module.ServerRole{ .primary, .replica }, [_]i64{ 2, 2 }) |server, place| {
        const now_ns = bench.network.now_ns;
        const reader = try bench.pool.begin(&.{ .deadline_ns = now_ns + second_ns, .server = .replica, .after = position }, now_ns);
        const inside = try bench.submit_in(reader, SelectPlace, .{}, second_ns);
        const done = try bench.commit(reader, second_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{ .{ .handle = inside, .outcome = .in_transaction }, .{ .handle = done, .outcome = .committed } });
        try testing.expectEqual(server, bench.record.server);
        try testing.expectEqual(place, bench.record.place);
        apply(&bench, 2);
    }
    try bench.finish(0);
}

test "a position comes with what did what it was for, and with nothing else" {
    var bench: Bench = undefined;
    try start(&bench);
    const now_ns = bench.network.now_ns;
    const failed = try bench.pool.submit(InsertTwice, .{ .id = 1 }, &with_position(&bench), now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = failed, .cause = .server, .outcome = .not_committed }});
    const read = try bench.pool.submit(Select, .{}, &.{ .deadline_ns = now_ns + second_ns, .server = .replica, .wants_position = true }, now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = read, .outcome = .committed }});
    try testing.expectEqual(1, @intFromEnum(bench.record.position.?));
    // A rollback, and a commit that no server learned of.
    const rolled_back = try bench.begin(second_ns);
    _ = try bench.submit_in(rolled_back, Insert, .{ .id = 1 }, second_ns);
    _ = try bench.pool.rollback(rolled_back, &with_position(&bench), now_ns);
    try bench.run_for(0);
    try testing.expectEqual(null, bench.record.position);
    _ = try bench.pool.commit(try bench.begin(second_ns), &with_position(&bench), now_ns);
    try bench.run_for(0);
    try testing.expectEqual(null, bench.record.position);
    // The wait for a standby was canceled, so a replica can lack the change for ever.
    var options = with_position(&bench);
    options.deadline_ns = bench.network.now_ns + second_ns;
    bench.record.finals_count = 0;
    const warned = try bench.pool.submit(InsertStandby, .{ .id = 1 }, &options, bench.network.now_ns);
    try bench.run_for(3 * second_ns);
    try bench.expect_finals(&.{.{ .handle = warned, .outcome = .committed }});
    try testing.expect(bench.record.warnings == 1 and bench.record.position == null);
    try testing.expectEqual(4, bench.network.last_process_id);
    try bench.finish(0);
}

test "a position that does not come holds up the end of its request for the time of a probe" {
    var bench: Bench = undefined;
    try init(&bench);
    bench.network.script = fixtures.answers_with_slow_position;
    try bench.run_for(second_ns);
    const handle = try bench.pool.submit(Insert, .{ .id = 1 }, &with_position(&bench), bench.network.now_ns);
    try bench.run_for(fixtures.config.probe_wait_ns - 1);
    try bench.expect_finals(&.{});
    try testing.expectEqual(1, bench.pool.status().busy);
    try bench.run_for(1);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(null, bench.record.position);
    // Nobody waits for the position of a request that failed, and its connection still does not wait for ever.
    try bench.run_for(second_ns);
    const failed = try bench.pool.submit(InsertTwice, .{ .id = 1 }, &with_position(&bench), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = failed, .cause = .server, .outcome = .not_committed }});
    try testing.expectEqual(1, bench.pool.status().busy);
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a request that was stopped ends in time, also when the position does not come" {
    var bench: Bench = undefined;
    try init(&bench);
    bench.network.script = fixtures.answers_with_late_insert;
    try bench.run_for(second_ns);
    const handle = try bench.pool.submit(Insert, .{ .id = 1 }, &with_position(&bench), bench.network.now_ns);
    try bench.run_for(0);
    // The cancel does not reach the server, so the insert commits.
    bench.network.hosts[0].kind = .down;
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(fixtures.config.cancel_wait_ns - 1);
    try bench.expect_finals(&.{});
    try bench.run_for(1);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(null, bench.record.position);
    try bench.finish(0);
}

test "a program can stop what waits for the position of a replica" {
    var bench: Bench = undefined;
    try init(&bench);
    bench.network.script = fixtures.answers_with_slow_position;
    try bench.run_for(second_ns);
    const position: Position = @enumFromInt(1);
    var options = after(&bench, position);
    options.deadline_ns = bench.network.now_ns + 10 * second_ns;
    const canceled = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    try bench.run_for(0);
    try testing.expect(bench.pool.cancel(canceled, bench.network.now_ns));
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = canceled, .cause = .canceled, .outcome = .committed }});
    try testing.expectEqual(0, bench.record.rows_count);
    // The deadline comes first.
    options.deadline_ns = bench.network.now_ns + second_ns / 2;
    const late = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    try bench.run_for(3 * second_ns);
    try testing.expectEqual(1, bench.record.finals_count);
    try testing.expectEqual(.deadline, bench.record.finals[0].cause);
    try testing.expectEqual(late, bench.record.finals[0].handle);
    bench.record.finals_count = 0;
    try bench.finish(0);
}

test "a transaction that waits for the position of a replica ends in each way" {
    const Way = enum { commit, rollback, abandon, cancel_statement, deadline, close };
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var bench: Bench = undefined;
        try init(&bench);
        bench.network.script = fixtures.answers_with_slow_position;
        try bench.run_for(second_ns);
        const now_ns = bench.network.now_ns;
        const transaction = try bench.pool.begin(&.{ .deadline_ns = now_ns + 5 * second_ns, .server = .replica, .after = @enumFromInt(1) }, now_ns);
        const inside = try bench.submit_in(transaction, Select, .{}, 5 * second_ns);
        try bench.run_for(0);
        try testing.expectEqual(1, bench.pool.status().replicas.busy);
        switch (way) {
            .commit => _ = try bench.commit(transaction, 5 * second_ns),
            .rollback => _ = try bench.rollback(transaction, 5 * second_ns),
            .abandon => bench.pool.abandon(transaction, now_ns),
            .cancel_statement => {
                try testing.expect(bench.pool.cancel(inside, now_ns));
                _ = try bench.commit(transaction, 5 * second_ns);
            },
            .deadline => bench.network.hosts[0].kind = .down,
            .close => {
                try bench.finish(1);
                continue;
            },
        }
        // No answer comes in the time of a probe, so the primary runs it.
        try bench.run_for(3 * second_ns);
        const finals = bench.record.finals[0..bench.record.finals_count];
        try testing.expectEqual(@as(usize, switch (way) {
            .abandon, .deadline => 1,
            else => 2,
        }), finals.len);
        try testing.expectEqual(inside, finals[0].handle);
        switch (way) {
            .commit => try testing.expect(finals[0].cause == null and finals[1].outcome == .committed and bench.record.server == .primary),
            .rollback => try testing.expect(finals[0].cause == .transaction_aborted and finals[1].cause == null),
            .abandon => try testing.expectEqual(.transaction_aborted, finals[0].cause),
            .cancel_statement => try testing.expect(finals[0].cause == .canceled and finals[1].cause == .transaction_aborted),
            .deadline => try testing.expectEqual(null, finals[0].cause),
            .close => unreachable,
        }
        bench.record.finals_count = 0;
        // The connections are idle again, and no server had to roll back what it never learned of.
        try testing.expectEqual(2, bench.pool.status().replicas.idle);
        try bench.finish(@intFromBool(way == .deadline));
    }
}

test "a replica rolls back no transaction that it never learned of" {
    for ([_]bool{ false, true }) |is_abandoned| {
        var bench: Bench = undefined;
        try init(&bench);
        bench.network.script = fixtures.answers_with_late_position;
        try bench.run_for(second_ns);
        const now_ns = bench.network.now_ns;
        const transaction = try bench.pool.begin(&.{ .deadline_ns = now_ns + second_ns / 8, .server = .replica, .after = @enumFromInt(1) }, now_ns);
        const inside = try bench.submit_in(transaction, Select, .{}, second_ns);
        try bench.run_for(0);
        try testing.expectEqual(1, bench.pool.status().replicas.busy);
        if (is_abandoned) bench.pool.abandon(transaction, now_ns);
        // The answer comes in time, so the connection stays. The log of the pool has no notice of a ROLLBACK.
        const connections = bench.network.hosts[1].connections + bench.network.hosts[2].connections;
        try bench.run_for(second_ns);
        try bench.expect_finals(&.{.{ .handle = inside, .cause = if (is_abandoned) .transaction_aborted else .deadline, .outcome = .not_committed }});
        try testing.expectEqual(2, bench.pool.status().replicas.idle);
        try testing.expectEqual(connections, bench.network.hosts[1].connections + bench.network.hosts[2].connections);
        if (!is_abandoned) bench.pool.abandon(transaction, bench.network.now_ns);
        try bench.finish(0);
    }
}

/// Whether a request waits for the position of a replica.
fn has_waiting(bench: *const Bench) bool {
    for (&bench.pool.internal.requests) |*slot| if (slot.after != null) return true;
    return false;
}

test "a transaction whose statements all end before they go out has no end for the server" {
    for ([_]bool{ false, true }) |is_commit| {
        var bench: Bench = undefined;
        try init(&bench);
        bench.network.script = fixtures.answers_with_late_position;
        try bench.run_for(second_ns);
        const now_ns = bench.network.now_ns;
        const transaction = try bench.pool.begin(&.{ .deadline_ns = now_ns + second_ns, .server = .replica, .after = @enumFromInt(1) }, now_ns);
        const inside = try bench.submit_in(transaction, Select, .{}, second_ns);
        apply(&bench, 1);
        // The replica says its position, and the statement does not go out before the next turn.
        for (0..limits.position_steps_max) |_| {
            if (!has_waiting(&bench)) break;
            bench.network.is_quiet = false;
            _ = try bench.network.step(now_ns + second_ns);
            try testing.expect(!try bench.take_events());
        }
        try testing.expect(bench.pool.cancel(inside, bench.network.now_ns));
        const end = if (is_commit) try bench.commit(transaction, second_ns) else try bench.rollback(transaction, second_ns);
        try bench.run_for(second_ns);
        try bench.expect_finals(&.{
            .{ .handle = inside, .cause = .canceled, .outcome = .not_committed },
            .{ .handle = end, .cause = if (is_commit) .transaction_aborted else null, .outcome = .not_committed },
        });
        // The connection is free again. The log of the pool has no notice of an end with no transaction.
        try testing.expectEqual(2, bench.pool.status().replicas.idle);
        try bench.finish(0);
    }
}

test "a pool that takes any server knows no position" {
    var bench: pool_bench.Bench(fixtures.small) = undefined;
    var config = fixtures.config;
    config.require = .any;
    try bench.start(&config);
    const options: RequestOptions = .{ .deadline_ns = second_ns, .server = .replica, .after = @enumFromInt(1) };
    try testing.expectError(error.PositionNeedsPrimary, bench.pool.submit(Select, .{}, &options, bench.network.now_ns));
    try testing.expectError(error.PositionNeedsPrimary, bench.pool.begin(&.{ .deadline_ns = second_ns, .after = @enumFromInt(1) }, bench.network.now_ns));
    try bench.finish(0);
}

test "a request that the primary runs again has the times and the server of its last run" {
    var bench: Bench = undefined;
    try start(&bench);
    apply(&bench, 1);
    const position = try write(&bench, Insert);
    const started_ns = bench.network.now_ns;
    var options = after(&bench, position);
    options.deadline_ns += 2 * fixtures.slow_ns;
    const handle = try bench.pool.submit_dynamic("SELECT slow", &.{}, &options, started_ns);
    try bench.run_for(2 * fixtures.slow_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    const span = bench.record.span;
    try testing.expect(span.server == .primary and span.endpoint == 0);
    try testing.expectEqual(started_ns, span.submitted_ns);
    try testing.expectEqual(started_ns + fixtures.slow_ns, span.sent_ns);
    try testing.expectEqual(started_ns + 2 * fixtures.slow_ns, span.answered_ns);
    try bench.finish(0);
}

test "a request that the program stopped, or whose replica is gone, does not go to the primary" {
    const Way = enum { cancel, crash, close };
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var bench: Bench = undefined;
        try start(&bench);
        apply(&bench, 1);
        const position = try write(&bench, Insert);
        const handle = try bench.pool.submit(SelectSlow, .{}, &after(&bench, position), bench.network.now_ns);
        try bench.run_for(0);
        try testing.expectEqual(1, bench.pool.status().replicas.busy);
        const cause: Cause = switch (way) {
            .cancel => cause: {
                // With no primary, a request that waits for one has no end.
                bench.network.hosts[0].kind = .down;
                bench.network.crash_host(0);
                try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
                break :cause .canceled;
            },
            .crash => cause: {
                for (1..3) |host| bench.network.crash_host(host);
                break :cause .connection;
            },
            .close => {
                try bench.finish(0);
                continue;
            },
        };
        try bench.run_for(0);
        try testing.expectEqual(1, bench.record.finals_count);
        try testing.expectEqual(cause, bench.record.finals[0].cause);
        bench.record.finals_count = 0;
        try bench.finish(0);
    }
}

test "a replica that became the primary runs a request once, also when it looks behind" {
    var bench: Bench = undefined;
    try start(&bench);
    for (1..3) |host| bench.network.promote(host);
    // The pool does not know it before the first answer.
    const changed = try bench.pool.submit(Insert, .{ .id = 1 }, &after(&bench, never_reached), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = changed, .outcome = .committed }});
    try bench.expect_committed(&.{1});
    // The program does not get rows that lack a change, and no other server can run the request again.
    const read = try bench.pool.submit(Select, .{}, &after(&bench, never_reached), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = read, .cause = .connection, .outcome = .committed }});
    try testing.expectEqual(0, bench.record.rows_count);
    try bench.finish(0);
}
