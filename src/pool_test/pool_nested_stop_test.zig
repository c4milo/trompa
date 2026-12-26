//! Transactions inside a transaction that end before their time: a cancel, a deadline, a server that refuses a command and a
//! connection that is lost (docs/design.md §7, "Nested transactions").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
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

test "a cancel of a statement inside undoes its transaction alone" {
    for ([_]bool{ false, true }) |is_sent| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(3 * minute_ns);
        const before = try bench.submit_in(outer, Insert, .{ .id = 1 }, second_ns);
        const inner = try bench.begin_in(outer);
        const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, 2 * minute_ns);
        try bench.run_for(second_ns);
        const waiting = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, 2 * minute_ns);
        const kept = try bench.commit(inner, 2 * minute_ns);
        const behind = try bench.submit_in(outer, InsertThird, .{ .id = 1 }, 2 * minute_ns);
        try testing.expect(bench.pool.cancel(if (is_sent) running else waiting, bench.network.now_ns));
        const end = try bench.commit(outer, 2 * minute_ns);
        try bench.run_for(2 * minute_ns);
        if (is_sent) try bench.expect_finals(&.{
            .{ .handle = before, .outcome = .in_transaction },
            .{ .handle = running, .cause = .canceled, .outcome = .not_committed },
            .{ .handle = waiting, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = kept, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = behind, .outcome = .in_transaction },
            .{ .handle = end, .outcome = .committed },
        }) else try bench.expect_finals(&.{
            .{ .handle = before, .outcome = .in_transaction },
            .{ .handle = waiting, .cause = .canceled, .outcome = .not_committed },
            // The program did not stop this one, so it ran to its end.
            .{ .handle = running, .outcome = .in_transaction },
            .{ .handle = kept, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = behind, .outcome = .in_transaction },
            .{ .handle = end, .outcome = .committed },
        });
        try bench.expect_committed(&.{ 1, 0, 1 });
        try testing.expectEqual(0, bench.network.database.committed[fixtures.slow]);
        try testing.expectEqual(@as(usize, @intFromBool(is_sent)), bench.network.cancels);
        try bench.finish(0);
    }
}

test "the time of the end of an inner transaction is over, so it is undone and the outer one goes on" {
    for ([_]bool{ false, true }) |is_canceled| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(3 * minute_ns);
        const inner = try bench.begin_in(outer);
        const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, 2 * minute_ns);
        try bench.run_for(0);
        const kept = try bench.commit(inner, if (is_canceled) 2 * minute_ns else second_ns);
        const behind = try bench.submit_in(outer, Insert, .{ .id = 1 }, 2 * minute_ns);
        if (is_canceled) try testing.expect(bench.pool.cancel(kept, bench.network.now_ns));
        const end = try bench.commit(outer, 2 * minute_ns);
        try bench.run_for(5 * second_ns);
        const cause: @FieldType(pool_bench.Final, "cause") = if (is_canceled) .canceled else .deadline;
        try bench.expect_finals(&.{
            .{ .handle = running, .cause = cause, .outcome = .not_committed },
            .{ .handle = kept, .cause = cause, .outcome = .not_committed },
            .{ .handle = behind, .outcome = .in_transaction },
            .{ .handle = end, .outcome = .committed },
        });
        try bench.expect_committed(&.{1});
        try testing.expectEqual(1, bench.network.cancels);
        try bench.finish(0);
    }
}

test "a program cancels the end of an inner transaction that the server never learned of" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(minute_ns);
    const inner = try bench.begin_in(outer);
    const inside = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, minute_ns);
    const kept = try bench.commit(inner, minute_ns);
    try testing.expect(bench.pool.cancel(kept, bench.network.now_ns));
    const behind = try bench.submit_in(outer, Insert, .{ .id = 1 }, minute_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = inside, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = kept, .cause = .canceled, .outcome = .not_committed },
        .{ .handle = behind, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 1, 0 });
    try bench.finish(0);
}

test "the deadline of the outer transaction ends each one inside" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(2 * second_ns);
    const middle = try bench.begin_in(outer);
    const inner = try bench.begin_in(middle);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, minute_ns);
    try bench.run_for(0);
    const waiting = try bench.submit_in(inner, Insert, .{ .id = 1 }, minute_ns);
    const inner_end = try bench.commit(inner, minute_ns);
    try bench.run_for(5 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = waiting, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = inner_end, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = running, .cause = .deadline, .outcome = .not_committed },
    });
    // The connection is free for others, before the program ends anything.
    try testing.expectEqual(1, bench.pool.status().idle);
    const late = try bench.submit_in(middle, Insert, .{ .id = 1 }, second_ns);
    const middle_end = try bench.commit(middle, second_ns);
    const undone = try bench.rollback(try bench.begin_in(outer), second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = late, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = middle_end, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = undone, .outcome = .not_committed },
        .{ .handle = end, .cause = .deadline, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{0});
    try bench.finish(0);
}

test "a lost connection loses each transaction, and nothing committed" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(3 * minute_ns);
    const before = try bench.submit_in(outer, Insert, .{ .id = 1 }, minute_ns);
    const inner = try bench.begin_in(outer);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, minute_ns);
    const kept = try bench.commit(inner, minute_ns);
    const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, minute_ns);
    try bench.run_for(second_ns);
    bench.network.crash();
    try bench.run_for(second_ns);
    const other = try bench.begin_in(outer);
    const late = try bench.submit_in(other, InsertNext, .{ .id = 1 }, minute_ns);
    const other_end = try bench.commit(other, minute_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = before, .outcome = .in_transaction },
        .{ .handle = running, .cause = .connection, .outcome = .not_committed },
        .{ .handle = kept, .cause = .connection, .outcome = .not_committed },
        .{ .handle = behind, .cause = .connection, .outcome = .not_committed },
        .{ .handle = late, .cause = .connection, .outcome = .not_committed },
        .{ .handle = other_end, .cause = .connection, .outcome = .not_committed },
        .{ .handle = end, .cause = .connection, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{ 0, 0 });
    try bench.finish(0);
}

test "a server that refuses a savepoint goes back to the one before it, and the outer transaction goes on" {
    var bench: Bench = undefined;
    try bench.start_with(&fixtures.config, fixtures.answers_without_second_savepoint);
    const outer = try bench.begin(second_ns);
    const middle = try bench.begin_in(outer);
    const inner = try bench.begin_in(middle);
    const refused = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, second_ns);
    const inner_end = try bench.commit(inner, second_ns);
    const inside = try bench.submit_in(middle, Insert, .{ .id = 1 }, second_ns);
    const middle_end = try bench.commit(middle, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = refused, .cause = .server, .outcome = .not_committed },
        .{ .handle = inner_end, .cause = .transaction_aborted, .outcome = .not_committed },
        // The server has no savepoint for the inner one, so it goes back to the one of the middle one.
        .{ .handle = inside, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = middle_end, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 0, 0 });
    try bench.finish(0);
}

test "a server that does not go back leaves the outer transaction with a rollback alone" {
    var bench: Bench = undefined;
    try bench.start_with(&fixtures.config, fixtures.answers_without_way_back);
    const outer = try bench.begin(second_ns);
    const inner = try bench.begin_in(outer);
    const failing = try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns);
    const kept = try bench.commit(inner, second_ns);
    const behind = try bench.submit_in(outer, Insert, .{ .id = 1 }, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = failing, .cause = .server, .outcome = .not_committed },
        .{ .handle = behind, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = kept, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{0});
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a pool that closes ends each transaction, and the program ends them after it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(minute_ns);
    const inner = try bench.begin_in(outer);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, minute_ns);
    try bench.run_for(0);
    const waiting = try bench.submit_in(inner, Insert, .{ .id = 1 }, minute_ns);
    // The two transactions are still open, and the program has their slots.
    try bench.finish(2);
    const inner_end = try bench.commit(inner, second_ns);
    const end = try bench.commit(outer, second_ns);
    _ = try bench.take_events();
    try bench.expect_finals(&.{
        .{ .handle = waiting, .cause = .closed, .outcome = .not_committed },
        .{ .handle = running, .cause = .closed, .outcome = .not_committed },
        .{ .handle = inner_end, .cause = .closed, .outcome = .not_committed },
        .{ .handle = end, .cause = .closed, .outcome = .not_committed },
    });
}

test "a cancel that can still act ends the outer transaction too" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(3 * minute_ns);
    const inner = try bench.begin_in(outer);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, fixtures.slow_ns - second_ns / 10);
    try bench.run_for(second_ns);
    // The server takes the cancel, and its answer is lost. The statement ends before the cancel acts.
    bench.network.faults.crash = 1;
    bench.network.faults.cancel_ns_max = limits.cancel_ns_max;
    try bench.run_for(fixtures.slow_ns - second_ns - second_ns / 10);
    bench.network.faults.crash = 0;
    try bench.run_for(second_ns);
    const kept = try bench.commit(inner, minute_ns);
    const behind = try bench.submit_in(outer, Insert, .{ .id = 1 }, minute_ns);
    const end = try bench.commit(outer, minute_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = running, .outcome = .in_transaction },
        .{ .handle = kept, .cause = .connection, .outcome = .not_committed },
        .{ .handle = behind, .cause = .connection, .outcome = .not_committed },
        .{ .handle = end, .cause = .connection, .outcome = .not_committed },
    });
    try testing.expectEqual(1, bench.network.terminate_count);
    try bench.expect_committed(&.{0});
    try bench.finish(0);
}

test "a rollback of the outer transaction leaves the end of the inner one that runs" {
    for ([_]bool{ false, true }) |is_failing| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(3 * minute_ns);
        const middle = try bench.begin_in(outer);
        const inner = try bench.begin_in(middle);
        const running = try if (is_failing) bench.submit_in(inner, InsertTwice, .{ .id = 1 }, minute_ns) else bench.submit_in(inner, Insert, .{ .id = 1 }, minute_ns);
        const kept = try bench.commit(inner, minute_ns);
        // The statement and its RELEASE are on their way.
        try bench.send_waiting();
        const end = try bench.rollback(outer, minute_ns);
        // The slot of the middle one is free, and another transaction takes it.
        const other = try bench.begin(minute_ns);
        const waiting = try bench.submit_in(other, InsertNext, .{ .id = 1 }, minute_ns);
        try bench.run_for(0);
        const outcome: core.Outcome = if (is_failing) .not_committed else .in_transaction;
        try bench.expect_finals(&.{
            .{ .handle = running, .cause = if (is_failing) .server else null, .outcome = outcome },
            .{ .handle = kept, .cause = if (is_failing) .transaction_aborted else null, .outcome = outcome },
            .{ .handle = end, .outcome = .not_committed },
            .{ .handle = waiting, .outcome = .in_transaction },
        });
        const other_end = try bench.commit(other, minute_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{.{ .handle = other_end, .outcome = .committed }});
        try bench.expect_committed(&.{ 0, 1 });
        try bench.finish(0);
    }
}

test "a rollback of an inner transaction is what the program asked for, though the outer one ends first" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(3 * minute_ns);
    const inner = try bench.begin_in(outer);
    const running = try bench.submit_in(inner, InsertSlow, .{ .id = 1 }, 2 * minute_ns);
    try bench.run_for(0);
    const undone = try bench.rollback(inner, 2 * minute_ns);
    const end = try bench.rollback(outer, 2 * minute_ns);
    try bench.run_for(fixtures.slow_ns);
    try bench.expect_finals(&.{
        .{ .handle = undone, .outcome = .not_committed },
        .{ .handle = running, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .not_committed },
    });
    try bench.finish(0);
}
