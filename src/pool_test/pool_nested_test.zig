//! Transactions inside a transaction, on a network that works (docs/design.md §7, "Nested transactions").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.nested);
const depth_max = pool_module.limits.nested_transactions_max;
const second_ns = pool_bench.second_ns;
const minute_ns = fixtures.minute_ns;

const Select = fixtures.Select;
const Insert = fixtures.Insert;
const InsertNext = fixtures.InsertNext;
const InsertThird = fixtures.InsertThird;
const InsertTwice = fixtures.InsertTwice;
const InsertLater = fixtures.InsertLater;
const InsertMismatched = fixtures.InsertMismatched;
const InsertSlow = fixtures.InsertSlow;

test "a transaction inside another one commits with it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const before = try bench.submit_in(outer, Insert, .{ .id = 1 }, second_ns);
    const inner = try bench.begin_in(outer);
    try testing.expectError(error.NestedTransactionOpen, bench.submit_in(outer, Select, .{}, second_ns));
    try testing.expectError(error.NestedTransactionOpen, bench.commit(outer, second_ns));
    try testing.expectError(error.NestedTransactionOpen, bench.begin_in(outer));
    const inside = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, second_ns);
    const kept = try bench.commit(inner, second_ns);
    try testing.expectEqual(@intFromEnum(inner), @intFromEnum(kept));
    try testing.expectError(error.TransactionEnded, bench.submit_in(inner, Select, .{}, second_ns));
    try testing.expectError(error.TransactionEnded, bench.begin_in(inner));
    try testing.expectError(error.TransactionEnded, bench.commit(inner, second_ns));
    const behind = try bench.submit_in(outer, InsertThird, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = before, .outcome = .in_transaction },
        .{ .handle = inside, .outcome = .in_transaction },
        .{ .handle = kept, .outcome = .in_transaction },
        .{ .handle = behind, .outcome = .in_transaction },
    });
    try bench.expect_committed(&.{ 0, 0, 0 });
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .outcome = .committed }});
    try bench.expect_committed(&.{ 1, 1, 1 });
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "the rollback of a transaction undoes it alone, whether its statements ran or not" {
    for ([_]bool{ false, true }) |has_run| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(second_ns);
        const before = try bench.submit_in(outer, Insert, .{ .id = 1 }, second_ns);
        const inner = try bench.begin_in(outer);
        const inside = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, second_ns);
        if (has_run) try bench.run_for(0);
        const undone = try bench.rollback(inner, second_ns);
        const behind = try bench.submit_in(outer, InsertThird, .{ .id = 1 }, second_ns);
        const end = try bench.commit(outer, second_ns);
        try bench.run_for(0);
        if (has_run) try bench.expect_finals(&.{
            .{ .handle = before, .outcome = .in_transaction },
            .{ .handle = inside, .outcome = .in_transaction },
            .{ .handle = undone, .outcome = .not_committed },
            .{ .handle = behind, .outcome = .in_transaction },
            .{ .handle = end, .outcome = .committed },
        }) else try bench.expect_finals(&.{
            // The server never learned of the inner one.
            .{ .handle = inside, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = undone, .outcome = .not_committed },
            .{ .handle = before, .outcome = .in_transaction },
            .{ .handle = behind, .outcome = .in_transaction },
            .{ .handle = end, .outcome = .committed },
        });
        try bench.expect_committed(&.{ 1, 0, 1 });
        try bench.finish(0);
    }
}

fn expect_inner_undone(comptime Failing: type, cause: core.Cause) !void {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const before = try bench.submit_in(outer, Insert, .{ .id = 1 }, second_ns);
    const inner = try bench.begin_in(outer);
    const failing = try bench.submit_in(inner, Failing, .{ .id = 1 }, second_ns);
    const beside = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, second_ns);
    const kept = try bench.commit(inner, second_ns);
    const behind = try bench.submit_in(outer, InsertThird, .{ .id = 1 }, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = before, .outcome = .in_transaction },
        .{ .handle = failing, .cause = cause, .outcome = .not_committed },
        .{ .handle = beside, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = kept, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = behind, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 1, 0, 1 });
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "a statement that fails ends its own transaction, and the one around it goes on" {
    try expect_inner_undone(InsertTwice, .server);
    try expect_inner_undone(InsertMismatched, .type_mismatch);
}

test "after a failure inside, the inner transaction takes nothing more, and its program ends it" {
    for ([_]bool{ false, true }) |is_commit| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(second_ns);
        const inner = try bench.begin_in(outer);
        const failing = try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{.{ .handle = failing, .cause = .server, .outcome = .not_committed }});
        const late = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
        const innermost = try bench.begin_in(inner);
        const later = try bench.submit_in(innermost, Insert, .{ .id = 1 }, second_ns);
        const never_sent = try bench.commit(innermost, second_ns);
        const undone = if (is_commit) try bench.commit(inner, second_ns) else try bench.rollback(inner, second_ns);
        const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, second_ns);
        const end = try bench.commit(outer, second_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{
            .{ .handle = late, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = later, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = never_sent, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = undone, .cause = if (is_commit) .transaction_aborted else null, .outcome = .not_committed },
            .{ .handle = behind, .outcome = .in_transaction },
            .{ .handle = end, .outcome = .committed },
        });
        try bench.expect_committed(&.{ 0, 1 });
        try bench.finish(0);
    }
}

test "a statement of the outer transaction that fails ends the inner one with it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const failing = try bench.submit_in(outer, InsertTwice, .{ .id = 1 }, second_ns);
    const inner = try bench.begin_in(outer);
    const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    const late = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
    const kept = try bench.commit(inner, second_ns);
    const undone = try bench.rollback(try bench.begin_in(outer), second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = failing, .cause = .server, .outcome = .not_committed },
        .{ .handle = inside, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = late, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = kept, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = undone, .outcome = .not_committed },
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{0});
    try bench.finish(0);
}

test "each of three transactions keeps or loses its own statements" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const middle = try bench.begin_in(outer);
    const inner = try bench.begin_in(middle);
    // The savepoints of both go out with it, and the way back is to the inner one alone.
    const failing = try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns);
    const undone = try bench.rollback(inner, second_ns);
    const first = try bench.submit_in(middle, Insert, .{ .id = 1 }, second_ns);
    const other = try bench.begin_in(middle);
    const second = try bench.submit_in(other, InsertNext, .{ .id = 1 }, second_ns);
    const other_kept = try bench.commit(other, second_ns);
    const middle_kept = try bench.commit(middle, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = failing, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = undone, .outcome = .not_committed },
        .{ .handle = first, .outcome = .in_transaction },
        .{ .handle = second, .outcome = .in_transaction },
        .{ .handle = other_kept, .outcome = .in_transaction },
        .{ .handle = middle_kept, .outcome = .in_transaction },
    });
    const last = try bench.begin_in(outer);
    const lost = try bench.submit_in(last, InsertThird, .{ .id = 1 }, second_ns);
    const innermost = try bench.begin_in(last);
    const lost_too = try bench.submit_in(innermost, InsertThird, .{ .id = 2 }, second_ns);
    const innermost_kept = try bench.commit(innermost, second_ns);
    try bench.run_for(0);
    const last_undone = try bench.rollback(last, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = lost, .outcome = .in_transaction },
        .{ .handle = lost_too, .outcome = .in_transaction },
        .{ .handle = innermost_kept, .outcome = .in_transaction },
        .{ .handle = last_undone, .outcome = .not_committed },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 1, 1, 0 });
    try bench.finish(0);
}

test "a failure in the innermost of three transactions leaves the other two" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const middle = try bench.begin_in(outer);
    const inner = try bench.begin_in(middle);
    const failing = try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns);
    const inner_end = try bench.commit(inner, second_ns);
    const first = try bench.submit_in(middle, Insert, .{ .id = 1 }, second_ns);
    const middle_end = try bench.commit(middle, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = failing, .cause = .server, .outcome = .not_committed },
        .{ .handle = inner_end, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = first, .outcome = .in_transaction },
        .{ .handle = middle_end, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{1});
    try bench.finish(0);
}

test "a transaction with no statement ends with no round trip, and the server never learns of it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const kept = try bench.commit(try bench.begin_in(outer), second_ns);
    const undone = try bench.rollback(try bench.begin_in(outer), second_ns);
    bench.pool.abandon(try bench.begin_in(outer), bench.network.now_ns);
    _ = try bench.take_events();
    try bench.expect_finals(&.{ .{ .handle = kept, .outcome = .in_transaction }, .{ .handle = undone, .outcome = .not_committed } });
    const end = try bench.commit(outer, second_ns);
    _ = try bench.take_events();
    try bench.expect_finals(&.{.{ .handle = end, .outcome = .committed }});
    try bench.finish(0);
}

test "a transaction whose own statements are none is kept with those of the one inside it" {
    for ([_]bool{ false, true }) |is_kept| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(second_ns);
        const middle = try bench.begin_in(outer);
        const inner = try bench.begin_in(middle);
        const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
        const inner_end = try bench.commit(inner, second_ns);
        if (!is_kept) try bench.run_for(0);
        const middle_end = if (is_kept) try bench.commit(middle, second_ns) else try bench.rollback(middle, second_ns);
        const end = try bench.commit(outer, second_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{
            .{ .handle = inside, .outcome = .in_transaction },
            .{ .handle = inner_end, .outcome = .in_transaction },
            .{ .handle = middle_end, .outcome = if (is_kept) .in_transaction else .not_committed },
            .{ .handle = end, .outcome = .committed },
        });
        try bench.expect_committed(&.{@intFromBool(is_kept)});
        try bench.finish(0);
    }
}

test "the rollback of the outer transaction ends those inside, and so does an abandon" {
    for ([_]bool{ false, true }) |is_abandoned| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(second_ns);
        const middle = try bench.begin_in(outer);
        const ran = try bench.submit_in(middle, Insert, .{ .id = 1 }, second_ns);
        const inner = try bench.begin_in(middle);
        const ran_too = try bench.submit_in(inner, InsertNext, .{ .id = 1 }, second_ns);
        try bench.run_for(0);
        const waiting = try bench.submit_in(inner, InsertThird, .{ .id = 1 }, second_ns);
        const end: ?pool_module.Handle = if (is_abandoned) null else try bench.rollback(outer, second_ns);
        if (is_abandoned) bench.pool.abandon(outer, bench.network.now_ns);
        for ([_]pool_module.Transaction{ outer, middle, inner }) |transaction| {
            try testing.expectError(error.TransactionEnded, bench.submit_in(transaction, Select, .{}, second_ns));
        }
        try bench.run_for(0);
        const finals = [_]pool_bench.Final{
            .{ .handle = ran, .outcome = .in_transaction },
            .{ .handle = ran_too, .outcome = .in_transaction },
            .{ .handle = waiting, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = end orelse .none, .outcome = .not_committed },
        };
        try bench.expect_finals(finals[0 .. finals.len - @intFromBool(is_abandoned)]);
        try bench.expect_committed(&.{ 0, 0, 0 });
        try testing.expectEqual(1, bench.pool.status().idle);
        // Each slot is free again.
        try bench.finish(0);
    }
}

test "an abandon of an inner transaction undoes it with no event" {
    for ([_]bool{ false, true }) |has_failed| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(second_ns);
        const inner = try bench.begin_in(outer);
        const inside = if (has_failed) try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns) else try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{.{ .handle = inside, .cause = if (has_failed) .server else null, .outcome = if (has_failed) .not_committed else .in_transaction }});
        bench.pool.abandon(inner, bench.network.now_ns);
        bench.pool.abandon(inner, bench.network.now_ns);
        const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, second_ns);
        const end = try bench.commit(outer, second_ns);
        try bench.run_for(0);
        try bench.expect_finals(&.{ .{ .handle = behind, .outcome = .in_transaction }, .{ .handle = end, .outcome = .committed } });
        try bench.expect_committed(&.{ 0, 1 });
        try bench.finish(0);
    }
}

test "transactions go in each other up to a depth" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    var open: [depth_max + 1]pool_module.Transaction = undefined;
    open[0] = try bench.begin(second_ns);
    for (open[1..], open[0..depth_max]) |*inner, outer| inner.* = try bench.begin_in(outer);
    try testing.expectError(error.NestedTooDeep, bench.begin_in(open[depth_max]));
    const statement = try bench.submit_in(open[depth_max], Insert, .{ .id = 1 }, second_ns);
    var ends: [depth_max + 1]pool_module.Handle = undefined;
    for (0..open.len) |index| {
        const place = depth_max - index;
        ends[index] = try bench.commit(open[place], second_ns);
    }
    try bench.run_for(0);
    var finals: [depth_max + 2]pool_bench.Final = undefined;
    finals[0] = .{ .handle = statement, .outcome = .in_transaction };
    for (finals[1..], ends) |*final, end| final.* = .{ .handle = end, .outcome = .in_transaction };
    finals[depth_max + 1].outcome = .committed;
    try bench.expect_finals(&finals);
    try bench.expect_committed(&.{1});
    try bench.finish(0);
}

const plain: usize = 0;
const at_end: usize = 9;

/// What gives the row of the COPY at `index`.
fn giver(comptime index: usize) fn (*pool_bench.Record, *pool_module.CopyWriter) anyerror!void {
    return struct {
        fn give(_: *pool_bench.Record, writer: *pool_module.CopyWriter) !void {
            try testing.expect(try copy_fixtures.put(writer, index));
            writer.finish();
        }
    }.give;
}

fn expect_copy_inside(comptime copy: usize) !void {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = giver(copy);
    const outer = try bench.begin(second_ns);
    const inner = try bench.begin_in(outer);
    const options: pool_module.CopyOptions = .{ .deadline_ns = bench.network.now_ns + second_ns, .transaction = inner };
    const before = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
    const load = try copy_fixtures.submit(&bench.pool, copy, &options, bench.network.now_ns);
    const inner_end = try bench.commit(inner, second_ns);
    const behind = try bench.submit_in(outer, InsertNext, .{ .id = 1 }, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    const is_good = copy == plain;
    try bench.expect_finals(&.{
        .{ .handle = before, .outcome = .in_transaction },
        .{ .handle = load, .cause = if (is_good) null else .server, .outcome = if (is_good) .in_transaction else .not_committed },
        .{ .handle = inner_end, .cause = if (is_good) null else .transaction_aborted, .outcome = if (is_good) .in_transaction else .not_committed },
        .{ .handle = behind, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{ @intFromBool(is_good), 1 });
    try bench.finish(0);
}

test "a COPY runs inside, and one that fails is undone with its transaction" {
    try expect_copy_inside(plain);
    try expect_copy_inside(at_end);
}

test "the commit of the outer transaction alone gives a position" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const inner = try bench.begin_in(outer);
    const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, second_ns);
    var options = bench.within(second_ns);
    options.wants_position = true;
    const kept = try bench.pool.commit(inner, &options, bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = inside, .outcome = .in_transaction }, .{ .handle = kept, .outcome = .in_transaction } });
    try testing.expectEqual(null, bench.record.position);
    const end = try bench.pool.commit(outer, &options, bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .outcome = .committed }});
    try testing.expect(bench.record.position != null);
    try bench.finish(0);
}

test "a commit of the outer transaction that fails takes the inner one with it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const inner = try bench.begin_in(outer);
    const inside = try bench.submit_in(inner, InsertLater, .{ .id = 1 }, second_ns);
    const kept = try bench.commit(inner, second_ns);
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = inside, .outcome = .in_transaction },
        .{ .handle = kept, .outcome = .in_transaction },
        .{ .handle = end, .cause = .server, .outcome = .not_committed },
    });
    try bench.finish(0);
}

test "the commit of the outer transaction waits for an inner one that can still fail" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const outer = try bench.begin(second_ns);
    const before = try bench.submit_in(outer, Insert, .{ .id = 1 }, second_ns);
    const inner = try bench.begin_in(outer);
    const failing = try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns);
    const kept = try bench.commit(inner, second_ns);
    try bench.send_waiting();
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = before, .outcome = .in_transaction },
        .{ .handle = failing, .cause = .server, .outcome = .not_committed },
        .{ .handle = kept, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{1});
    try bench.finish(0);
}

test "the end of a transaction that failed takes one round trip, whatever the program asks for" {
    var steps: [2]usize = undefined;
    for (&steps, [_]bool{ false, true }) |*count, is_commit| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const outer = try bench.begin(second_ns);
        const inner = try bench.begin_in(outer);
        const failing = try bench.submit_in(inner, InsertTwice, .{ .id = 1 }, second_ns);
        try bench.run_for(0);
        const before = bench.network.steps;
        const inner_end = if (is_commit) try bench.commit(inner, second_ns) else try bench.rollback(inner, second_ns);
        try bench.run_for(0);
        count.* = bench.network.steps - before;
        try bench.expect_finals(&.{
            .{ .handle = failing, .cause = .server, .outcome = .not_committed },
            .{ .handle = inner_end, .cause = if (is_commit) .transaction_aborted else null, .outcome = .not_committed },
        });
        bench.pool.abandon(outer, bench.network.now_ns);
        try bench.finish(0);
    }
    try testing.expectEqual(steps[0], steps[1]);
}

test "a transaction whose statements are all undone waits for no connection" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const slow = try bench.submit(InsertSlow, .{ .id = 1 }, 2 * minute_ns);
    const outer = try bench.begin(3 * minute_ns);
    const inner = try bench.begin_in(outer);
    const inside = try bench.submit_in(inner, Insert, .{ .id = 1 }, 2 * minute_ns);
    const undone = try bench.rollback(inner, 2 * minute_ns);
    // The only connection is free for it as soon as the slow one has ended.
    const other = try bench.submit(InsertNext, .{ .id = 1 }, 2 * minute_ns);
    try bench.run_for(fixtures.slow_ns);
    try bench.expect_finals(&.{
        .{ .handle = inside, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = undone, .outcome = .not_committed },
        .{ .handle = slow, .outcome = .committed },
        .{ .handle = other, .outcome = .committed },
    });
    const end = try bench.commit(outer, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .outcome = .committed }});
    try bench.finish(0);
}
