//! How a request ends before its time: its deadline, a cancel, and a server that is silent (docs/design.md
//! §7 and §8).
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const second_ns = pool_bench.second_ns;

const Select = fixtures.Select;
const Insert = fixtures.Insert;
const InsertNext = fixtures.InsertNext;
const InsertSlow = fixtures.InsertSlow;
const InsertStandby = fixtures.InsertStandby;
const InsertTwice = fixtures.InsertTwice;

test "a deadline ends a request that waits, and the server never learns of it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const began_ns = bench.network.now_ns;
    const running = try bench.submit(InsertSlow, .{ .id = 1 }, 2 * fixtures.slow_ns);
    const waiting = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = waiting, .cause = .deadline, .outcome = .not_committed }});
    try testing.expectEqual(began_ns + second_ns, bench.record.ended_at_ns);
    try bench.run_for(fixtures.slow_ns);
    try bench.expect_finals(&.{.{ .handle = running, .outcome = .committed }});
    try bench.expect_committed(&.{0});
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "a request can pass its deadline before the first turn" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const late = try bench.submit(Insert, .{ .id = 1 }, 0);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = late, .cause = .deadline, .outcome = .not_committed }});
    try bench.finish(0);
}

test "a deadline and a cancel end a statement that runs, and its connection goes on" {
    for ([_]bool{ false, true }) |is_cancel| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const began_ns = bench.network.now_ns;
        const handle = try bench.submit(InsertSlow, .{ .id = 1 }, 3 * second_ns);
        const behind = try bench.submit(Insert, .{ .id = 1 }, 5 * second_ns);
        try bench.run_for(second_ns);
        if (is_cancel) try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
        try bench.run_for(3 * second_ns);
        try bench.expect_finals(&.{
            .{ .handle = handle, .cause = if (is_cancel) .canceled else .deadline, .outcome = .not_committed },
            .{ .handle = behind, .outcome = .committed },
        });
        try testing.expect(!bench.pool.cancel(handle, bench.network.now_ns));
        try testing.expectEqual(began_ns + if (is_cancel) second_ns else 3 * second_ns, bench.record.ended_at_ns);
        try testing.expectEqual(1, bench.network.cancels);
        // One session for the pool, and one for the cancel.
        try testing.expectEqual(2, bench.sessions_started());
        try testing.expectEqual(1, bench.pool.status().idle);
        try bench.finish(0);
    }
}

test "a server that cannot be canceled loses its connection, and the outcome is unknown" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const began_ns = bench.network.now_ns;
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    bench.network.hosts[0].kind = .down;
    try bench.run_for(second_ns + second_ns / 2);
    // The connection of the cancel failed, which says nothing of the pool's own.
    try testing.expectEqual(null, bench.pool.status().last_failure);
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .unknown }});
    try testing.expectEqual(began_ns + second_ns + fixtures.config.cancel_wait_ns, bench.record.ended_at_ns);
    try testing.expectEqual(0, bench.pool.status().idle);
    try bench.finish(0);
    // The server did go on.
    try testing.expectEqual(1, bench.network.database.committed[fixtures.slow]);
}

test "a commit is never canceled, and it can be unknown" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const began_ns = bench.network.now_ns;
    const transaction = try bench.begin(10 * second_ns);
    const statement = try bench.submit_in(transaction, InsertStandby, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(3 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = statement, .outcome = .in_transaction },
        .{ .handle = end, .cause = .deadline, .outcome = .unknown },
    });
    try testing.expectEqual(began_ns + second_ns + fixtures.config.cancel_wait_ns, bench.record.ended_at_ns);
    // The pool made no connection for a cancel. The second one is for what comes next.
    try testing.expect(bench.network.cancels == 0 and bench.network.hosts[0].attempts == 2);
    try testing.expectEqual(1, bench.network.database.committed[fixtures.standby]);
    try bench.finish(0);
}

test "a cancel that meets the wait for a standby leaves the statement committed, with a warning" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.submit(InsertStandby, .{ .id = 1 }, second_ns);
    try bench.run_for(3 * second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(1, bench.record.warnings);
    try testing.expectEqual(1, bench.network.cancels);
    try bench.finish(0);
}

test "the deadline of a transaction rolls it back, and its commit fails" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(2 * second_ns);
    const statement = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const outside = try bench.submit(InsertNext, .{ .id = 1 }, 5 * second_ns);
    try bench.run_for(3 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = statement, .outcome = .in_transaction },
        .{ .handle = outside, .outcome = .committed },
    });
    const late = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = late, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = end, .cause = .deadline, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{ 0, 1 });
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "the deadline of a transaction ends its statement that runs" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(2 * second_ns);
    const running = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, 5 * second_ns);
    try bench.run_for(second_ns);
    const waiting = try bench.submit_in(transaction, Insert, .{ .id = 1 }, 5 * second_ns);
    try bench.run_for(3 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = waiting, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = running, .cause = .deadline, .outcome = .not_committed },
    });
    const end = try bench.rollback(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = end, .outcome = .not_committed }});
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(1, bench.network.cancels);
    try bench.finish(0);
}

test "a cancel of one statement ends its transaction" {
    for ([_]bool{ false, true }) |is_sent| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const transaction = try bench.begin(10 * second_ns);
        const running = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, 5 * second_ns);
        try bench.run_for(second_ns);
        const waiting = try bench.submit_in(transaction, Insert, .{ .id = 1 }, 5 * second_ns);
        const last = try bench.submit_in(transaction, InsertNext, .{ .id = 1 }, 5 * second_ns);
        try testing.expect(!bench.pool.cancel(@enumFromInt(@intFromEnum(transaction)), bench.network.now_ns));
        try testing.expect(bench.pool.cancel(if (is_sent) running else waiting, bench.network.now_ns));
        const end = try bench.commit(transaction, 8 * second_ns);
        try bench.run_for(fixtures.slow_ns);
        if (is_sent) try bench.expect_finals(&.{
            .{ .handle = running, .cause = .canceled, .outcome = .not_committed },
            .{ .handle = waiting, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = last, .cause = .transaction_aborted, .outcome = .not_committed },
            .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
        }) else try bench.expect_finals(&.{
            .{ .handle = waiting, .cause = .canceled, .outcome = .not_committed },
            .{ .handle = last, .cause = .transaction_aborted, .outcome = .not_committed },
            // Its own deadline came first.
            .{ .handle = running, .cause = .deadline, .outcome = .not_committed },
            .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
        });
        try bench.expect_committed(&.{ 0, 0 });
        try testing.expectEqual(0, bench.network.database.committed[fixtures.slow]);
        try bench.finish(0);
    }
}

test "a cancel stops the rows of a manual flow" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    var options = bench.within(5 * second_ns);
    options.flow = .manual;
    const handle = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{});
    try testing.expectEqual(fixtures.rows_count, bench.record.rows_count);
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(second_ns);
    // The server had ended the statement before the cancel came.
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a statement with its commit behind it can still be canceled" {
    for ([_]bool{ false, true }) |is_late_commit| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const transaction = try bench.begin(10 * second_ns);
        const statement = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, if (is_late_commit) 5 * second_ns else second_ns);
        const end = try bench.commit(transaction, if (is_late_commit) second_ns else 5 * second_ns);
        try bench.run_for(4 * second_ns);
        try bench.expect_finals(&.{
            .{ .handle = statement, .cause = .deadline, .outcome = .not_committed },
            .{ .handle = end, .cause = if (is_late_commit) .deadline else .transaction_aborted, .outcome = .not_committed },
        });
        try testing.expectEqual(1, bench.network.cancels);
        try testing.expectEqual(1, bench.pool.status().idle);
        try testing.expectEqual(2, bench.sessions_started());
        try bench.finish(0);
    }
}

test "after a cancel, a transaction takes no more statements" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(5 * second_ns);
    const canceled = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    try testing.expect(bench.pool.cancel(canceled, bench.network.now_ns));
    const late = try bench.submit_in(transaction, InsertNext, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = canceled, .cause = .canceled, .outcome = .not_committed },
        .{ .handle = late, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "what ends one statement ends those that went out with it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(10 * second_ns);
    const first = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, 8 * second_ns);
    const second = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const third = try bench.submit_in(transaction, InsertNext, .{ .id = 1 }, 8 * second_ns);
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = first, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = second, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = third, .cause = .deadline, .outcome = .not_committed },
    });
    bench.pool.abandon(transaction, bench.network.now_ns);
    try bench.finish(0);
}

/// A transaction whose commit waits for a standby, behind a statement that ends in `fixtures.slow_ns`.
fn start_standby(bench: *Bench, transaction: pool_module.Transaction, statement_ns: u64) !struct { pool_module.Handle, pool_module.Handle } {
    const first = try bench.submit_in(transaction, InsertStandby, .{ .id = 1 }, constants.slow_times * fixtures.slow_ns);
    const second = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, statement_ns);
    return .{ first, second };
}

test "a statement that ends before its cancel arrives leaves its commit alone" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(constants.slow_times * fixtures.slow_ns);
    const statements = try start_standby(&bench, transaction, fixtures.slow_ns - second_ns / 2);
    const end = try bench.commit(transaction, constants.slow_times * fixtures.slow_ns);
    try bench.run_for(0);
    bench.network.hosts[0].kind = .down;
    try bench.run_for(3 * fixtures.slow_ns);
    try bench.expect_finals(&.{
        .{ .handle = statements[0], .outcome = .in_transaction },
        .{ .handle = statements[1], .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "a late commit still ends in time when the statements before it end" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const began_ns = bench.network.now_ns;
    const transaction = try bench.begin(constants.slow_times * fixtures.slow_ns);
    const statements = try start_standby(&bench, transaction, constants.slow_times * fixtures.slow_ns);
    const deadline_ns = fixtures.slow_ns - second_ns / 2;
    const end = try bench.commit(transaction, deadline_ns);
    try bench.run_for(0);
    bench.network.hosts[0].kind = .down;
    try bench.run_for(3 * fixtures.slow_ns);
    try bench.expect_finals(&.{
        .{ .handle = statements[0], .outcome = .in_transaction },
        .{ .handle = statements[1], .outcome = .in_transaction },
        .{ .handle = end, .cause = .deadline, .outcome = .unknown },
    });
    try testing.expectEqual(began_ns + deadline_ns + fixtures.config.cancel_wait_ns, bench.record.ended_at_ns);
    try bench.finish(0);
}

test "a commit does not follow a statement that the server may never end" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(10 * second_ns);
    const running = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    bench.network.hosts[0].kind = .down;
    try bench.run_for(second_ns + second_ns / 2);
    const end = try bench.commit(transaction, 5 * second_ns);
    try bench.run_for(second_ns);
    // The server never got the commit, so its outcome is known.
    try bench.expect_finals(&.{
        .{ .handle = running, .cause = .deadline, .outcome = .not_committed },
        .{ .handle = end, .cause = .connection, .outcome = .not_committed },
    });
    try bench.finish(0);
}

test "the first reason to stop a request is the one that it gives" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(10 * second_ns);
    const running = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, 5 * second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(second_ns / 2);
    bench.network.hosts[0].kind = .down;
    try testing.expect(bench.pool.cancel(running, bench.network.now_ns));
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{
        .{ .handle = running, .cause = .canceled, .outcome = .unknown },
        .{ .handle = end, .cause = .deadline, .outcome = .unknown },
    });
    try bench.finish(0);
}

test "a transaction says why it was lost, also after its deadline" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const statement = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    bench.network.crash();
    try bench.run_for(2 * second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = statement, .outcome = .in_transaction },
        .{ .handle = end, .cause = .connection, .outcome = .not_committed },
    });
    try bench.finish(0);
}

test "an error of the server says more than a cancel that came with it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.network.faults.is_random = true;
    const handle = try bench.submit(InsertTwice, .{ .id = 1 }, second_ns);
    const server = &bench.network.session_of(1).server;
    bench.network.is_quiet = false;
    for (0..limits.rounds_max) |_| {
        if (server.flushed_len > 0) break;
        _ = try bench.network.step(bench.network.now_ns + second_ns);
    }
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .server, .outcome = .not_committed }});
    try testing.expectEqualStrings("items_pkey", bench.record.constraint[0..bench.record.constraint_len]);
    try bench.finish(0);
}

test "a cancel drops rows that the program did not take, and the request says so" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.submit(Select, .{}, 5 * second_ns);
    try bench.run_untaken(0);
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .canceled, .outcome = .committed }});
    try testing.expectEqual(0, bench.record.rows_count);
    try bench.finish(0);
}

test "a cancel of the commit leaves the last event of a statement" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(10 * second_ns);
    const running = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, 5 * second_ns);
    const end = try bench.commit(transaction, 5 * second_ns);
    try bench.run_untaken(second_ns);
    try testing.expect(bench.pool.cancel(running, bench.network.now_ns));
    try bench.run_untaken(0);
    try testing.expect(bench.pool.cancel(end, bench.network.now_ns));
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{
        .{ .handle = running, .cause = .canceled, .outcome = .not_committed },
        .{ .handle = end, .cause = .canceled, .outcome = .not_committed },
    });
    try bench.finish(0);
}

test "the end of a transaction goes out as soon as no statement waits before it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(3 * fixtures.slow_ns);
    const running = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, 2 * fixtures.slow_ns);
    try bench.run_for(second_ns);
    const waiting = try bench.submit_in(transaction, InsertNext, .{ .id = 1 }, 2 * fixtures.slow_ns);
    // The pool looks at the connection of the transaction again.
    try testing.expectEqual(bench.network.now_ns, bench.pool.deadline());
    const end = try bench.commit(transaction, 2 * fixtures.slow_ns);
    var operations: [pool_module.Pool(fixtures.small).operations_max]pool_module.Operation = undefined;
    try testing.expectEqual(0, bench.pool.turn(bench.network.now(), &operations));
    try testing.expect(bench.pool.cancel(waiting, bench.network.now_ns));
    const sent_before = bench.network.sessions[0].server.input_bytes;
    try bench.run_for(0);
    try testing.expect(bench.network.sessions[0].server.input_bytes > sent_before);
    try bench.expect_finals(&.{.{ .handle = waiting, .cause = .canceled, .outcome = .not_committed }});
    try bench.run_for(fixtures.slow_ns);
    try bench.expect_finals(&.{ .{ .handle = running, .outcome = .in_transaction }, .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed } });
    try bench.finish(0);
}
