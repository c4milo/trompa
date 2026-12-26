//! What a program gets from a pool on a network that works: statements, batches and transactions (docs/design.md
//! §4, §6 and §7).
const std = @import("std");
const testing = std.testing;
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const pool_module = @import("pool");
const Handle = pool_module.Handle;
const Select = fixtures.Select;
const Value = @import("value").Value;
const parameters_max = @import("value").limits.parameters_max;
const second_ns = pool_bench.second_ns;

const Insert = fixtures.Insert;
const InsertNext = fixtures.InsertNext;
const InsertThird = fixtures.InsertThird;
const InsertTwice = fixtures.InsertTwice;
const InsertLater = fixtures.InsertLater;
const InsertMismatched = fixtures.InsertMismatched;

test "statements, a batch, SQL of run time and a script" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const pool = &bench.pool;
    const now_ns = bench.network.now_ns;
    const options = bench.within(second_ns);
    const first = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    const second = try bench.submit(Select, .{}, second_ns);
    const batch = try pool.submit_batch(.{ .{ InsertNext, .{ .id = 2 } }, .{ Select, .{} }, .{ InsertThird, .{ .id = 3 } } }, &options, now_ns);
    const dynamic = try pool.submit_dynamic("SELECT items", &.{}, &options, now_ns);
    const script = try pool.submit_script("INSERT 3; INSERT 4", &options, now_ns);
    try testing.expectEqual(5, pool.status().queued);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = first, .outcome = .committed },
        .{ .handle = second, .outcome = .committed },
        .{ .handle = batch, .outcome = .committed },
        .{ .handle = dynamic, .outcome = .committed },
        .{ .handle = script, .outcome = .committed },
    });
    try testing.expectEqual(3 * fixtures.rows_count, bench.record.rows_count);
    try bench.expect_committed(&.{ 1, 1, 1, 1, 1, 0 });
    try testing.expectEqual(1, bench.sessions_started());
    try bench.finish(0);
}

test "a failure says what the server said, and the others run" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const twice = try bench.submit(InsertTwice, .{ .id = 1 }, second_ns);
    const later = try bench.submit(InsertLater, .{ .id = 1 }, second_ns);
    const mismatched = try bench.submit(InsertMismatched, .{ .id = 1 }, second_ns);
    const good = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = twice, .cause = .server, .outcome = .not_committed },
        .{ .handle = later, .cause = .server, .outcome = .not_committed },
        .{ .handle = mismatched, .cause = .type_mismatch, .outcome = .not_committed },
        .{ .handle = good, .outcome = .committed },
    });
    try testing.expectEqualStrings("items_pkey", bench.record.constraint[0..bench.record.constraint_len]);
    try bench.finish(0);
}

test "SQL that is known only at run time runs in its transaction, in the order of its statements" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const options = bench.within(second_ns);
    const now_ns = bench.network.now_ns;
    const before = try bench.submit_in(transaction, fixtures.Insert, .{ .id = 1 }, second_ns);
    const items = try bench.pool.submit_dynamic_in(transaction, "SELECT items", &.{}, &options, now_ns);
    const behind = try bench.pool.submit_dynamic_in(transaction, "SELECT items", &.{}, &options, now_ns);
    try testing.expectError(error.TransactionControl, bench.pool.submit_dynamic_in(transaction, "COMMIT", &.{}, &options, now_ns));
    try bench.run_for(0);
    try bench.expect_committed(&.{0});
    try testing.expectEqual(2 * fixtures.rows.len, bench.record.rows_count);
    const end = try bench.commit(transaction, second_ns);
    try testing.expectError(error.TransactionEnded, bench.pool.submit_dynamic_in(transaction, "SELECT items", &.{}, &options, now_ns));
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = before, .outcome = .in_transaction },
        .{ .handle = items, .outcome = .in_transaction },
        .{ .handle = behind, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.expect_committed(&.{1});
    try bench.finish(0);
}

test "a request that the pool cannot take is refused at once" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const pool = &bench.pool;
    const now_ns = bench.network.now_ns;
    const options = bench.within(second_ns);
    try testing.expectError(error.TransactionControl, pool.submit_dynamic("COMMIT", &.{}, &options, now_ns));
    try testing.expectError(error.ZeroByteInText, pool.submit_dynamic("a\x00", &.{}, &options, now_ns));
    try testing.expectError(error.ZeroByteInText, pool.submit_script("a\x00", &options, now_ns));
    try testing.expectError(error.RequestTooLarge, pool.submit_script("a" ** 257, &options, now_ns));
    const values = [_]Value{.{ .int8 = 1 }} ** (parameters_max + 1);
    try testing.expectError(error.TooManyParameters, pool.submit_dynamic("SELECT items", &values, &options, now_ns));
    try testing.expectError(error.RequestTooLarge, pool.submit_dynamic("SELECT items", values[0..parameters_max], &options, now_ns));
    try testing.expectError(error.RequestTooLarge, pool.submit_dynamic("SELECT items", values[0 .. parameters_max / 2], &options, now_ns));
    try testing.expectError(error.InvalidUtf8, pool.submit_dynamic("SELECT items", &.{.{ .text = "\xff" }}, &options, now_ns));
    // Each slot is still free.
    for (0..pool.internal.requests.len) |_| _ = try bench.submit(Select, .{}, second_ns);
    try testing.expectError(error.QueueFull, bench.submit(Select, .{}, second_ns));
    try testing.expectError(error.QueueFull, bench.begin(second_ns));
    try bench.run_for(0);
    try testing.expectEqual(pool.internal.requests.len, bench.record.finals_count);
    try bench.finish(0);
    try testing.expectError(error.Closed, bench.submit(Select, .{}, second_ns));
    try testing.expectError(error.Closed, bench.begin(second_ns));
}

test "a transaction commits its statements, which the program can send without a wait" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    try testing.expectEqual(1, bench.pool.status().transactions);
    // The program can wait for ever here, because no event comes.
    try testing.expect(!bench.pool.has_requests());
    const first = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    try testing.expect(bench.pool.has_requests());
    const second = try bench.submit_in(transaction, Select, .{}, second_ns);
    // It waits behind the transaction, on the one connection.
    const outside = try bench.submit(InsertNext, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = first, .outcome = .in_transaction }, .{ .handle = second, .outcome = .in_transaction } });
    try bench.expect_committed(&.{ 0, 0 });
    const third = try bench.submit_in(transaction, InsertThird, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try testing.expectError(error.TransactionEnded, bench.submit_in(transaction, Select, .{}, second_ns));
    try testing.expectError(error.TransactionEnded, bench.commit(transaction, second_ns));
    try testing.expectError(error.TransactionEnded, bench.rollback(transaction, second_ns));
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = third, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
        .{ .handle = outside, .outcome = .committed },
    });
    try bench.expect_committed(&.{ 1, 1, 1 });
    try testing.expectEqual(@intFromEnum(transaction), @intFromEnum(end));
    try testing.expect(!bench.pool.has_requests());
    try bench.finish(0);
}

test "a rollback drops the statements that wait, and an abandon gives no event" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const first = try bench.begin(second_ns);
    const ran = try bench.submit_in(first, Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    const waited = try bench.submit_in(first, InsertNext, .{ .id = 1 }, second_ns);
    const end = try bench.rollback(first, second_ns);
    // The statement that waited has ended, and the rollback goes on.
    try testing.expect(bench.pool.has_requests());
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = ran, .outcome = .in_transaction },
        .{ .handle = waited, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .outcome = .not_committed },
    });
    const second = try bench.begin(second_ns);
    const other = try bench.submit_in(second, InsertThird, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    bench.pool.abandon(second, bench.network.now_ns);
    bench.pool.abandon(second, bench.network.now_ns);
    try testing.expectError(error.TransactionEnded, bench.commit(second, second_ns));
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = other, .outcome = .in_transaction }});
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.expect_committed(&.{ 0, 0, 0 });
    try bench.finish(0);
}

test "a transaction with no statement ends with no round trip" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const committed = try bench.commit(try bench.begin(second_ns), second_ns);
    const rolled_back = try bench.rollback(try bench.begin(second_ns), second_ns);
    bench.pool.abandon(try bench.begin(second_ns), bench.network.now_ns);
    // A statement that no connection got ends with the transaction.
    const queued = try bench.begin(second_ns);
    const waited = try bench.submit_in(queued, Insert, .{ .id = 1 }, second_ns);
    const dropped = try bench.rollback(queued, second_ns);
    _ = try bench.take_events();
    try bench.expect_finals(&.{
        .{ .handle = committed, .outcome = .committed },
        .{ .handle = rolled_back, .outcome = .not_committed },
        .{ .handle = waited, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = dropped, .outcome = .not_committed },
    });
    try testing.expectEqual(0, bench.pool.status().queued);
    try bench.run_for(0);
    try bench.expect_committed(&.{0});
    try bench.finish(0);
}

test "a statement that fails ends its transaction, and the commit says so" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const first = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const bad = try bench.submit_in(transaction, InsertTwice, .{ .id = 1 }, second_ns);
    const behind = try bench.submit_in(transaction, InsertNext, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = first, .outcome = .in_transaction },
        .{ .handle = bad, .cause = .server, .outcome = .not_committed },
        .{ .handle = behind, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{ 0, 0 });
    try bench.finish(0);
}

test "a statement with another type stops those that go out with it, and its transaction" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const first = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const bad = try bench.submit_in(transaction, InsertMismatched, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = bad, .cause = .type_mismatch, .outcome = .not_committed },
        .{ .handle = first, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try bench.expect_committed(&.{0});
    try bench.finish(0);
}

test "after a failure, a transaction takes no more statements" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const bad = try bench.submit_in(transaction, InsertTwice, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    const late = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    // The server does not learn of it.
    try testing.expect(try bench.take_events());
    try bench.expect_finals(&.{
        .{ .handle = bad, .cause = .server, .outcome = .not_committed },
        .{ .handle = late, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try bench.finish(0);
}

test "a manual flow reads the next rows when the program asks for them" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    var options = bench.within(second_ns);
    options.flow = .manual;
    options.token = 7;
    const handle = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    const behind = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_untaken(0);
    const event = bench.pool.take().?;
    try testing.expect(event.kind == .rows and event.token == 7);
    // The program keeps the event while it waits, so the pool has nothing for it.
    try testing.expect(bench.pool.deadline().? > bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{});
    try testing.expect(bench.pool.more(handle));
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = handle, .outcome = .committed }, .{ .handle = behind, .outcome = .committed } });
    try testing.expect(!bench.pool.more(handle));
    try bench.finish(0);
}

test "a program can ask for the next rows before it lets go of the last ones" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    var options = bench.within(second_ns);
    options.flow = .manual;
    const handle = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    try bench.run_untaken(0);
    try testing.expect(bench.pool.take().?.kind == .rows);
    try testing.expect(bench.pool.has_requests());
    try testing.expect(bench.pool.more(handle));
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try bench.finish(0);
}

/// The rows of a manual flow, right after the receive that brought them. The pool then waits for the program.
fn take_rows(bench: *Bench) !Handle {
    var options = bench.within(second_ns);
    options.flow = .manual;
    const handle = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    // The request goes out now, and the answer comes after it.
    try bench.send_waiting();
    try testing.expectEqual(null, bench.pool.take());
    try bench.network.run_due();
    try testing.expect(bench.pool.take().?.kind == .rows);
    try testing.expectEqual(null, bench.pool.take());
    return handle;
}

test "an event comes with the call that made it, and waits for no turn" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    _ = try bench.submit(Select, .{}, second_ns);
    try bench.run_for(0);
    const first = try take_rows(&bench);
    try testing.expect(bench.pool.more(first));
    try testing.expect(bench.pool.take().?.kind == .done);
    const second = try take_rows(&bench);
    try testing.expect(bench.pool.cancel(second, bench.network.now_ns));
    // The program has each row, and the server ended the request before the cancel.
    try testing.expect(bench.pool.take().?.kind == .done);
    try bench.run_for(0);
    _ = try take_rows(&bench);
    bench.pool.close(bench.network.now_ns);
    try testing.expect(bench.pool.take().?.kind == .failed);
    try bench.finish(0);
}

test "the events of two connections come in the order in which they happened" {
    var bench: pool_bench.Bench(fixtures.wide) = undefined;
    try bench.start(&fixtures.config);
    // The first connection prepares its statement, so it takes one more round trip than the second one.
    const first = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    const second = try bench.pool.submit_script("INSERT 1", &bench.within(second_ns), bench.network.now_ns);
    try bench.run_untaken(0);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = second, .outcome = .committed }, .{ .handle = first, .outcome = .committed } });
    try bench.finish(0);
}

test "events wait in the pool in their order, and the pool goes on" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const first = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const second = try bench.submit_in(transaction, Select, .{}, second_ns);
    const third = try bench.submit_in(transaction, InsertNext, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_untaken(0);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = first, .outcome = .in_transaction },
        .{ .handle = second, .outcome = .in_transaction },
        .{ .handle = third, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try bench.finish(0);
}

test "a turn with space for one operation gives the others at the next turns" {
    var bench: pool_bench.Bench(fixtures.wide) = undefined;
    try bench.start(&fixtures.config);
    for (0..fixtures.wide.connections) |_| _ = try bench.submit(Select, .{}, second_ns);
    var operation: [1]pool_module.Operation = undefined;
    for (0..fixtures.wide.connections) |index| {
        try testing.expectEqual(1, bench.pool.turn(bench.network.now(), &operation));
        try testing.expect(operation[0].kind == .send and operation[0].id.connection == index);
    }
    try testing.expectEqual(0, bench.pool.turn(bench.network.now(), &operation));
    // The last answer lay in the input until now, so this connection needs a receive too.
    try bench.start(&fixtures.config);
    _ = try bench.submit(Select, .{}, second_ns);
    try bench.run_untaken(0);
    while (try bench.take_events()) {}
    _ = try bench.submit(Select, .{}, second_ns);
    for ([_]@FieldType(pool_module.OperationId, "kind"){ .send, .receive }) |kind| {
        try testing.expectEqual(1, bench.pool.turn(bench.network.now(), &operation));
        try testing.expect(operation[0].id.kind == kind and operation[0].id.connection == 0);
    }
    try testing.expectEqual(0, bench.pool.turn(bench.network.now(), &operation));
}

test "a transaction goes on when a connection before it takes the last request that waits" {
    var bench: pool_bench.Bench(fixtures.wide) = undefined;
    try bench.start(&fixtures.config);
    var transactions: [fixtures.wide.connections]pool_module.Transaction = undefined;
    for (&transactions) |*transaction| {
        transaction.* = try bench.begin(second_ns);
        _ = try bench.submit_in(transaction.*, Select, .{}, second_ns);
        try bench.run_for(0);
    }
    // The last connection keeps its transaction, and the two before it can take a request.
    const last = transactions[transactions.len - 1];
    for (transactions[0 .. transactions.len - 1]) |transaction| _ = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    bench.record.finals_count = 0;
    const outside = try bench.submit(Select, .{}, second_ns);
    const inside = try bench.submit_in(last, Select, .{}, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = outside, .outcome = .committed }, .{ .handle = inside, .outcome = .in_transaction } });
    bench.pool.abandon(last, bench.network.now_ns);
    try bench.run_for(0);
    try bench.finish(0);
}

/// The place of a request's slot in the pool: the low bits of its handle.
fn place_of(handle: Handle) u16 {
    return @truncate(@intFromEnum(handle));
}

test "the next request takes the slot of the one that ended last" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const first = try bench.submit(Select, .{}, second_ns);
    const second = try bench.submit(Select, .{}, second_ns);
    try testing.expect(place_of(first) != place_of(second));
    try bench.run_for(0);
    const third = try bench.submit(Select, .{}, second_ns);
    try testing.expectEqual(place_of(second), place_of(third));
    try testing.expect(third != second);
    try bench.run_for(0);
    try bench.finish(0);
}

/// Two addresses with this distance are at one place of the first cache of each processor that trompa runs on.
const cache_way_bytes: usize = 4096;

test "two buffers of a kind do not begin at one place of the processor's cache" {
    var bench: pool_bench.Bench(fixtures.wide) = undefined;
    const outputs = &bench.pool.internal.outputs;
    const memories = &bench.pool.internal.request_memory;
    for ([_]usize{ @intFromPtr(&outputs[1]) - @intFromPtr(&outputs[0]), @intFromPtr(&memories[1]) - @intFromPtr(&memories[0]) }) |distance| {
        try testing.expect(distance % cache_way_bytes >= std.atomic.cache_line);
    }
}
