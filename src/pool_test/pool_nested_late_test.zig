//! Transactions inside a transaction, with a server that needs long for the way back to a savepoint, or that fails behind the
//! end of an inner one (docs/design.md §7, "Nested transactions").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.nested);
const second_ns = pool_bench.second_ns;

const Insert = fixtures.Insert;
const InsertNext = fixtures.InsertNext;
const InsertSlow = fixtures.InsertSlow;
const InsertThird = fixtures.InsertThird;
const InsertTwice = fixtures.InsertTwice;
const minute_ns = fixtures.minute_ns;

test "no cancel hits the way back" {
    for ([_]bool{ false, true }) |is_canceled| {
        try expect_spared(is_canceled, false);
        try expect_spared(is_canceled, true);
    }
}

/// The program, or the time, ends the wait for the end of the inner transaction while the server goes back. The outer one goes
/// on all the same.
fn expect_spared(is_canceled: bool, has_error: bool) !void {
    var bench: Bench = undefined;
    try bench.start_with(&fixtures.config, fixtures.answers_with_late_way_back);
    const outer = try bench.begin(minute_ns);
    const inner = try bench.begin_in(outer);
    const inside = if (has_error) try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns) else try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    const wait_ns: u64 = if (is_canceled) minute_ns else 1;
    const undone = if (has_error) try bench.commit(inner, wait_ns) else try bench.rollback(inner, wait_ns);
    const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, minute_ns);
    try bench.run_for(0);
    if (is_canceled) try testing.expect(bench.pool.cancel(undone, bench.network.now_ns));
    try bench.run_for(second_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    const reason: core.Cause = if (is_canceled) .canceled else .deadline;
    try bench.expect_finals(&.{
        .{ .handle = inside, .cause = if (has_error) .server else null, .outcome = if (has_error) .not_committed else .in_transaction },
        .{ .handle = undone, .cause = if (has_error) reason else null, .outcome = .not_committed },
        .{ .handle = behind, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 0, 1 });
    try testing.expectEqual(0, bench.network.cancels);
    try bench.finish(0);
}

test "the end of an inner transaction that is stopped does not wait for its way back for ever" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(minute_ns);
    const inner = try bench.begin_in(outer);
    const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, minute_ns);
    try bench.run_for(0);
    const undone = try bench.rollback(inner, second_ns);
    const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, minute_ns);
    // The server is silent from now on.
    bench.network.hosts[0].kind = .mute;
    for (&bench.network.sockets) |*socket| socket.is_silent = true;
    const began_ns = bench.network.now_ns;
    try bench.run_for(5 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = inside, .outcome = .in_transaction },
        .{ .handle = undone, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = behind, .cause = .connection, .outcome = .not_committed },
    });
    try testing.expectEqual(began_ns + second_ns + fixtures.config.cancel_wait_ns, bench.record.ended_at_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .cause = .connection, .outcome = .not_committed }});
    try bench.finish(0);
}

test "the rollback of the outer transaction waits for the way back that runs" {
    for ([_]bool{ false, true }) |is_abandoned| {
        var bench: Bench = undefined;
        try bench.start_with(&fixtures.config, fixtures.answers_with_late_way_back);
        const outer = try bench.begin(minute_ns);
        const inner = try bench.begin_in(outer);
        const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
        try bench.run_for(0);
        bench.pool.abandon(inner, bench.network.now_ns);
        const waiting = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, minute_ns);
        try bench.run_for(0);
        const end: ?pool_module.Handle = if (is_abandoned) null else try bench.rollback(outer, minute_ns);
        if (is_abandoned) bench.pool.abandon(outer, bench.network.now_ns);
        try bench.run_for(second_ns);
        const finals = [_]pool_bench.Final{
            .{ .handle = inside, .outcome = .in_transaction },
            .{ .handle = waiting, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = end orelse .none, .outcome = .not_committed },
        };
        try bench.expect_finals(finals[0 .. finals.len - @intFromBool(is_abandoned)]);
        try bench.expect_committed(&.{ 0, 0 });
        try testing.expectEqual(1, bench.pool.status().idle);
        try bench.finish(0);
    }
}

test "a server that fails behind the end of an inner transaction undoes the one around it" {
    var late_count: usize = 0;
    for (0..limits.cut_seeds_max) |seed| late_count += @intFromBool(try expect_middle_undone(seed));
    try testing.expect(late_count > 0);
}

/// The answer comes in random pieces. Returns whether the program had the end of the inner transaction before the pool read
/// the failure.
fn expect_middle_undone(seed: u64) !bool {
    var bench: Bench = undefined;
    try bench.start_with(&fixtures.config, fixtures.answers_with_failure_behind("2"));
    bench.network.draw = .init(seed);
    const outer = try bench.begin(minute_ns);
    const middle = try bench.begin_in(outer);
    const inner = try bench.begin_in(middle);
    const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, minute_ns);
    const kept = try bench.commit(inner, minute_ns);
    const finals = [_]pool_bench.Final{ .{ .handle = inside, .outcome = .in_transaction }, .{ .handle = kept, .outcome = .in_transaction } };
    bench.network.faults.is_random = true;
    for (0..limits.rounds_max) |_| {
        if (bench.record.finals_count == finals.len) break;
        bench.network.is_quiet = false;
        _ = try bench.network.step(bench.network.now_ns + second_ns);
        _ = try bench.take_events();
    }
    bench.network.faults.is_random = false;
    try bench.expect_finals(&finals);
    const is_late = bench.pool.internal.connections[0].running_count > 0;
    // The slot of the inner one is free, and another transaction takes it.
    const other = try bench.begin(minute_ns);
    const waiting = try bench.submit_in(other, InsertThird, .{ .id = 1 }, minute_ns);
    const middle_end = try bench.commit(middle, minute_ns);
    const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, minute_ns);
    const end = try bench.commit(outer, minute_ns);
    const other_end = try bench.commit(other, minute_ns);
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{
        .{ .handle = middle_end, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = behind, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
        .{ .handle = waiting, .outcome = .in_transaction },
        .{ .handle = other_end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 0, 1, 1 });
    try bench.finish(0);
    return is_late;
}

test "a server that fails behind the end of an inner transaction hurts no other one" {
    var bench: Bench = undefined;
    try bench.start_with(&fixtures.config, fixtures.answers_with_failure_behind("3"));
    const outer = try bench.begin(minute_ns);
    const undone = try bench.begin_in(outer);
    const inner = try bench.begin_in(try bench.begin_in(undone));
    const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, minute_ns);
    const kept = try bench.commit(inner, minute_ns);
    try bench.send_waiting();
    const undone_end = try bench.rollback(undone, minute_ns);
    const end = try bench.commit(outer, minute_ns);
    // The slot of the third one is free, and another transaction takes it.
    const other = try bench.begin(minute_ns);
    const waiting = try bench.submit_in(other, InsertNext, .{ .id = 1 }, minute_ns);
    const other_end = try bench.commit(other, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = inside, .outcome = .in_transaction },
        .{ .handle = kept, .outcome = .in_transaction },
        .{ .handle = undone_end, .outcome = .not_committed },
        .{ .handle = end, .outcome = .committed },
        .{ .handle = waiting, .outcome = .in_transaction },
        .{ .handle = other_end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 0, 1 });
    try bench.finish(0);
}

test "a way back that is late behind a stopped statement costs the connection" {
    var bench: Bench = undefined;
    try bench.start_with(&fixtures.config, fixtures.answers_with_slow_way_back);
    const outer = try bench.begin(3 * minute_ns);
    const inner = try bench.begin_in(outer);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, 2 * minute_ns);
    try bench.run_for(0);
    const kept = try bench.commit(inner, second_ns);
    const behind = try bench.submit_in(outer, Insert, .{ .id = 1 }, 3 * minute_ns);
    const began_ns = bench.network.now_ns;
    try bench.run_for(minute_ns / 2);
    try bench.expect_finals(&.{
        .{ .handle = running, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = kept, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = behind, .cause = .connection, .outcome = .not_committed },
    });
    try testing.expectEqual(1, bench.network.cancels);
    try testing.expectEqual(began_ns + second_ns + 2 * fixtures.config.cancel_wait_ns, bench.record.ended_at_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .cause = .connection, .outcome = .not_committed }});
    try bench.finish(0);
}

test "a way back does not wait for ever for a cancel that nobody answers" {
    var bench: Bench = undefined;
    var config = fixtures.config;
    config.startup_ns = minute_ns;
    try bench.start(&config);
    const outer = try bench.begin(3 * minute_ns);
    const inner = try bench.begin_in(outer);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, 2 * minute_ns);
    try bench.run_for(0);
    const deadline_ns = fixtures.slow_ns - second_ns / 2;
    const kept = try bench.commit(inner, deadline_ns);
    const behind = try bench.submit_in(outer, Insert, .{ .id = 1 }, 3 * minute_ns);
    // The session goes on, and a new connection gets no answer.
    bench.network.hosts[0].kind = .mute;
    const began_ns = bench.network.now_ns;
    try bench.run_for(fixtures.slow_ns + minute_ns / 2);
    try bench.expect_finals(&.{
        .{ .handle = running, .outcome = .in_transaction },
        .{ .handle = kept, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = behind, .cause = .connection, .outcome = .not_committed },
    });
    try testing.expectEqual(began_ns + deadline_ns + 2 * config.cancel_wait_ns, bench.record.ended_at_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .cause = .connection, .outcome = .not_committed }});
    try bench.finish(0);
}
