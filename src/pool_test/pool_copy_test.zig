//! What a program gets from a pool that runs a COPY: the writer, the data and the end (docs/design.md §4, "COPY").
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const CopyOptions = pool_module.CopyOptions;
const Handle = pool_module.Handle;
const Record = pool_bench.Record;
const CopyWriter = pool_module.CopyWriter;
const second_ns = pool_bench.second_ns;

const plain: usize = 0;
const text: usize = 4;
const at_once: usize = 8;
const Load = copy_fixtures.LoadInto(plain);
/// The place of `plain` in the database.
const place: usize = fixtures.writes_count + plain;

fn within(bench: *const Bench, transaction: pool_module.Transaction) CopyOptions {
    return .{ .deadline_ns = bench.network.now_ns + second_ns, .transaction = transaction };
}

fn submit(bench: *Bench, copy: usize, transaction: pool_module.Transaction) !Handle {
    return copy_fixtures.submit(&bench.pool, copy, &within(bench, transaction), bench.network.now_ns);
}

const two_rows = [_]Load.Row{ .{ .id = 0 }, .{ .id = 1 } };
const two_lines = "1\n2\n";

fn give_two(_: *Record, writer: *CopyWriter) !void {
    for (two_rows) |row| try testing.expect(try writer.put(Load, row));
    writer.finish();
}

/// One row at each event, and the end with the row after `two_rows`.
fn give_one(record: *Record, writer: *CopyWriter) !void {
    try testing.expect(try writer.put(Load, .{ .id = 1 }));
    if (record.writable_count > two_rows.len) writer.finish();
}

fn give_text(_: *Record, writer: *CopyWriter) !void {
    try testing.expectEqual(two_lines.len, try writer.write(two_lines));
    writer.finish();
}

fn give_nothing(_: *Record, _: *CopyWriter) !void {}

test "a load, a COPY of text and a COPY to the program" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = give_two;
    const load = try submit(&bench, plain, .none);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = load, .outcome = .committed }});
    try testing.expectEqual(2, bench.record.rows_affected);
    bench.record.give = give_text;
    const lines = try submit(&bench, text, .none);
    try bench.run_for(0);
    const out = try bench.pool.submit_copy(copy_fixtures.copy_out, &within(&bench, .none), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = lines, .outcome = .committed }, .{ .handle = out, .outcome = .committed } });
    try testing.expectEqual(fixtures.rows_count, bench.record.rows_count);
    try testing.expectEqual(fixtures.rows_count, bench.record.rows_affected);
    try testing.expectEqual(1, bench.network.database.committed[place]);
    try bench.finish(0);
}

test "`copy_writable` comes again and again with no word of the program" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = give_one;
    const load = try submit(&bench, plain, .none);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = load, .outcome = .committed }});
    try testing.expectEqual(3, bench.record.rows_affected);
    try bench.finish(0);
}

test "a program that writes nothing gets the writer again after `more`" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = give_nothing;
    const load = try submit(&bench, plain, .none);
    try bench.run_for(0);
    try testing.expectEqual(1, bench.record.writable_count);
    try testing.expect(bench.pool.more(load));
    try bench.run_for(0);
    try testing.expectEqual(2, bench.record.writable_count);
    bench.record.give = give_two;
    try testing.expect(bench.pool.more(load));
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = load, .outcome = .committed }});
    try testing.expect(!bench.pool.more(load));
    try bench.finish(0);
}

test "`more` counts when it comes before the program lets go of the writer" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const load = try submit(&bench, plain, .none);
    try bench.run_untaken(0);
    try testing.expect(bench.pool.take().?.kind == .copy_writable);
    try testing.expect(bench.pool.more(load));
    try testing.expect(bench.pool.take().?.kind == .copy_writable);
    bench.pool.internal.state.see(bench.network.now_ns);
    try testing.expect(bench.pool.take() == null);
    try testing.expect(bench.pool.cancel(load, bench.network.now_ns));
    try bench.finish(0);
}

test "with a manual flow, each event of a COPY waits for `more`" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = give_one;
    var options = within(&bench, .none);
    options.flow = .manual;
    const load = try copy_fixtures.submit(&bench.pool, plain, &options, bench.network.now_ns);
    for (1..4) |count| {
        try bench.run_for(0);
        try testing.expectEqual(count, bench.record.writable_count);
        _ = bench.pool.more(load);
    }
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = load, .outcome = .committed }});
    const out = try bench.pool.submit_copy(copy_fixtures.copy_out, &options, bench.network.now_ns);
    try bench.run_for(0);
    try testing.expectEqual(0, bench.record.finals_count);
    try testing.expect(bench.pool.more(out));
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = out, .outcome = .committed }});
    try bench.finish(0);
}

test "a program that stops a COPY keeps nothing of it, and its connection goes on" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const load = try submit(&bench, plain, .none);
    const next = try submit(&bench, text, .none);
    try bench.run_untaken(0);
    const writer = bench.pool.take().?.kind.copy_writable;
    try testing.expect(try writer.put(Load, .{ .id = 1 }));
    writer.finish();
    try testing.expect(bench.pool.cancel(load, bench.network.now_ns));
    try testing.expectError(error.DataEnded, writer.put(Load, .{ .id = 2 }));
    bench.record.give = give_text;
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = load, .cause = .canceled, .outcome = .not_committed }, .{ .handle = next, .outcome = .committed } });
    try testing.expectEqual(0, bench.network.database.committed[place]);
    try testing.expectEqual(bench.network.hosts[0].connections, 2);
    try bench.finish(0);
}

test "a `copy_writable` that the program did not take is gone when the request is stopped or the pool closes" {
    for ([_]bool{ false, true }) |is_close| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const load = try submit(&bench, plain, .none);
        try bench.run_untaken(0);
        if (is_close) bench.pool.close(bench.network.now_ns) else _ = bench.pool.cancel(load, bench.network.now_ns);
        try bench.run_for(second_ns);
        try testing.expectEqual(0, bench.record.writable_count);
        try bench.expect_finals(&.{.{ .handle = load, .cause = if (is_close) .closed else .canceled, .outcome = .not_committed }});
        try bench.finish(0);
    }
}

test "the deadline ends a COPY whose program gives nothing" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const load = try submit(&bench, plain, .none);
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = load, .cause = .deadline, .outcome = .not_committed }});
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a COPY of a transaction goes out alone, and the others wait for its end" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = give_two;
    const transaction = try bench.begin(second_ns);
    const first = try bench.submit_in(transaction, fixtures.Insert, .{ .id = 1 }, second_ns);
    const load = try submit(&bench, plain, transaction);
    const lines = try submit(&bench, plain + 1, transaction);
    const last = try bench.submit_in(transaction, fixtures.InsertNext, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    bench.record.give = give_any;
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = first, .outcome = .in_transaction },
        .{ .handle = load, .outcome = .in_transaction },
        .{ .handle = lines, .outcome = .in_transaction },
        .{ .handle = last, .outcome = .in_transaction },
        .{ .handle = end, .outcome = .committed },
    });
    try testing.expectEqualSlices(u32, &.{ 1, 1 }, bench.network.database.committed[place..][0..2]);
    try testing.expectError(error.TransactionEnded, submit(&bench, text, transaction));
    try bench.finish(0);
}

fn give_any(record: *Record, writer: *CopyWriter) !void {
    _ = if (record.writable_count == 1) try writer.put(Load, .{ .id = 1 }) else try writer.put(copy_fixtures.LoadInto(plain + 1), .{ .id = 1 });
    writer.finish();
}

test "a COPY that fails ends the statements of its transaction" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.record.give = give_row_of_failure;
    const transaction = try bench.begin(second_ns);
    const load = try submit(&bench, at_once, transaction);
    const last = try bench.submit_in(transaction, fixtures.Insert, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{
        .{ .handle = load, .cause = .server, .outcome = .not_committed },
        .{ .handle = last, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed },
    });
    try testing.expectEqualStrings("items_pkey", bench.record.constraint[0..bench.record.constraint_len]);
    try bench.finish(0);
}

fn give_row_of_failure(_: *Record, writer: *CopyWriter) !void {
    try testing.expect(try writer.put(copy_fixtures.LoadInto(at_once), .{ .id = 1 }));
}

test "text that is no COPY is refused at once" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const options = within(&bench, .none);
    const now_ns = bench.network.now_ns;
    try testing.expectError(error.NotCopy, bench.pool.submit_copy("SELECT items", &options, now_ns));
    try testing.expectError(error.ZeroByteInText, bench.pool.submit_copy("COPY a\x00", &options, now_ns));
    try testing.expectError(error.RequestTooLarge, bench.pool.submit_copy("COPY " ++ "a" ** 256, &options, now_ns));
    try bench.finish(0);
}
