//! What a pool says of each request and of each connection (docs/design.md §4, "Logs and traces").
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const LogEntry = pool_module.LogEntry;
const Tag = @typeInfo(LogEntry.Kind).@"union".tag_type.?;
const second_ns = pool_bench.second_ns;

/// These entries came in this order since the last call. Returns them.
fn expect_log(bench: *Bench, expected: []const Tag) ![]const LogEntry {
    const entries = bench.log.entries[0..bench.log.count];
    errdefer for (entries) |entry| std.debug.print("{f}\n", .{entry});
    try testing.expectEqual(expected.len, entries.len);
    for (expected, entries) |tag, entry| try testing.expectEqual(tag, std.meta.activeTag(entry.kind));
    bench.log.count = 0;
    return entries;
}

/// The final event of a request, whose span is valid until the next `take`.
fn take_final(bench: anytype) !pool_module.Event {
    for (0..limits.opening_steps_max * limits.opening_steps_max) |_| {
        const event = bench.pool.take() orelse {
            bench.network.is_quiet = false;
            _ = try bench.network.step(bench.network.now_ns + second_ns);
            continue;
        };
        if (event.kind == .done or event.kind == .failed) return event;
    }
    return error.NoFinalEvent;
}

test "a span has the times of its request, its SQL and its server" {
    var config = fixtures.config;
    config.endpoints = fixtures.endpoints[0..2];
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].kind = .down;
    const submitted_ns = bench.network.now_ns;
    _ = try bench.submit(fixtures.Select, .{}, 9 * second_ns);
    _ = try bench.submit(fixtures.SelectSlow, .{}, 2 * fixtures.slow_ns);
    const first = (try take_final(&bench)).kind.done;
    try testing.expectEqualStrings(fixtures.Select.description.sql, first.span.sql);
    try testing.expectEqual(1, first.span.statement_count);
    try testing.expectEqual(fixtures.rows_count, first.span.rows);
    try testing.expectEqual(1, first.span.endpoint);
    try testing.expectEqual(bench.network.last_process_id, first.span.process_id);
    try testing.expectEqual(submitted_ns, first.span.submitted_ns);
    const first_ended_ns = first.span.ended_ns;
    // The second one waited for the connection, and then for the server.
    const second = (try take_final(&bench)).kind.done;
    try testing.expectEqual(submitted_ns, second.span.submitted_ns);
    try testing.expect(second.span.sent_ns.? >= first_ended_ns);
    try testing.expect(second.span.answered_ns.? >= second.span.sent_ns.? + fixtures.slow_ns);
    try bench.finish(0);
}

test "the first answer and the end have a time each" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.pool.submit(fixtures.Select, .{}, &.{ .deadline_ns = 9 * second_ns, .flow = .manual }, 0);
    try bench.run_for(second_ns);
    try testing.expectEqual(fixtures.rows_count, bench.record.rows_count);
    // The program was slow with the rows, and the pool reads the end after them.
    try testing.expect(bench.pool.more(handle));
    const span = (try take_final(&bench)).kind.done.span;
    try testing.expect(span.answered_ns.? < second_ns);
    try testing.expect(span.ended_ns >= second_ns);
    try bench.finish(0);
}

test "a channel has its LISTEN in its span, whatever ran last" {
    var bench: pool_bench.Bench(fixtures.listening) = undefined;
    try bench.init(&fixtures.config);
    for ([_]bool{ false, true }) |was_sent| {
        const handle = try bench.pool.listen("changes", &.{}, bench.network.now_ns);
        if (was_sent) try bench.run_for(0);
        try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
        const span = (try take_final(&bench)).kind.failed.span;
        try testing.expectEqualStrings("LISTEN \"changes\"", span.sql);
        try testing.expectEqual(was_sent, span.sent_ns != null);
    }
    try bench.finish(0);
}

test "a request that no connection took has no place and no answer" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    bench.network.hosts[0].kind = .down;
    _ = try bench.pool.submit_dynamic("SELECT items", &.{}, &bench.within(second_ns), 0);
    const failure = (try take_final(&bench)).kind.failed;
    try testing.expectEqual(.deadline, failure.cause);
    try testing.expectEqualStrings("SELECT items", failure.span.sql);
    try testing.expectEqual(null, failure.span.sent_ns);
    try testing.expectEqual(null, failure.span.answered_ns);
    try testing.expectEqual(null, failure.span.endpoint);
    try testing.expect(failure.span.ended_ns >= second_ns);
    try bench.finish(0);
}

test "a request whose server is gone was sent and has no answer" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    _ = try bench.submit(fixtures.InsertSlow, .{ .id = 1 }, 2 * fixtures.slow_ns);
    try bench.run_for(second_ns);
    bench.network.crash();
    const failure = (try take_final(&bench)).kind.failed;
    try testing.expectEqual(.connection, failure.cause);
    try testing.expect(failure.span.sent_ns != null and failure.span.answered_ns == null);
    try bench.finish(0);
}

test "each kind of request has its SQL in its span" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const options = bench.within(second_ns);
    _ = try bench.pool.submit_batch(.{ .{ fixtures.Insert, .{ .id = 1 } }, .{ fixtures.Select, .{} } }, &options, 0);
    const batch = (try take_final(&bench)).kind.done;
    try testing.expectEqualStrings(fixtures.Insert.description.sql, batch.span.sql);
    try testing.expectEqual(2, batch.span.statement_count);
    _ = try bench.pool.submit_script("INSERT 1; INSERT 2", &options, 0);
    const script = (try take_final(&bench)).kind.done;
    try testing.expectEqualStrings("INSERT 1; INSERT 2", script.span.sql);
    inline for (.{ "COMMIT", "ROLLBACK" }) |sql| {
        const transaction = try bench.begin(second_ns);
        _ = try bench.submit_in(transaction, fixtures.Select, .{}, second_ns);
        try testing.expectEqualStrings(fixtures.Select.description.sql, (try take_final(&bench)).kind.done.span.sql);
        // The end of a transaction has its own times, and not those of `begin`.
        try bench.run_for(second_ns / 2);
        const ended_at_ns = bench.network.now_ns;
        _ = if (comptime std.mem.eql(u8, sql, "COMMIT")) try bench.commit(transaction, second_ns) else try bench.rollback(transaction, second_ns);
        const end = (try take_final(&bench)).kind.done;
        try testing.expectEqualStrings(sql, end.span.sql);
        try testing.expectEqual(ended_at_ns, end.span.submitted_ns);
    }
    try bench.finish(0);
}

test "the log has the start and the end of each connection, and why" {
    var config = fixtures.config;
    config.connection_age_ns = 20 * second_ns;
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].kind = .down;
    try bench.run_for(0);
    const failed = (try expect_log(&bench, &.{.start_failed}))[0].kind.start_failed;
    try testing.expectEqual(.connect, failed.cause);
    try testing.expectEqual(bench.pool.internal.state.reconnect.retry_at_ns - bench.network.now_ns, failed.retry_wait_ns);
    try testing.expect(failed.retry_wait_ns > 0);
    bench.network.hosts[0].kind = .up;
    try bench.run_for(config.backoff_ns_min);
    _ = try expect_log(&bench, &.{.opened});
    bench.network.crash();
    try bench.run_for(config.backoff_ns_min);
    const lost = try expect_log(&bench, &.{ .ended, .opened });
    try testing.expectEqual(.lost, lost[0].kind.ended.cause);
    try testing.expect(lost[0].kind.ended.retry_wait_ns > 0);
    bench.network.sockets[lost[1].connection].is_silent = true;
    try bench.run_for(config.idle_probe_ns + config.probe_wait_ns + config.backoff_ns_min);
    try testing.expectEqual(.no_answer, (try expect_log(&bench, &.{ .ended, .opened }))[0].kind.ended.cause);
    try bench.run_for(config.connection_age_ns);
    const aged = try expect_log(&bench, &.{ .ended, .opened });
    try testing.expectEqual(.age, aged[0].kind.ended.cause);
    try testing.expectEqual(0, aged[0].kind.ended.retry_wait_ns);
    try bench.finish(0);
    try testing.expectEqual(.closed, (try expect_log(&bench, &.{.ended}))[0].kind.ended.cause);
}

test "the log has how long a connection took to open" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    bench.network.faults.is_random = true;
    bench.network.now_ns = second_ns;
    try bench.run_for(second_ns);
    const opened = (try expect_log(&bench, &.{.opened}))[0];
    try testing.expect(opened.at_ns > second_ns);
    try testing.expectEqual(opened.at_ns - second_ns, opened.kind.opened.took_ns);
    try bench.finish(0);
}

test "a connection that the close of the pool ends in its login did not fail" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    bench.network.hosts[0].kind = .mute;
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.pool.status().starting);
    try bench.finish(0);
    _ = try expect_log(&bench, &.{});
}

test "the log says that a cancel went out, and that one could not" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const process_id = (try expect_log(&bench, &.{.opened}))[0].process_id;
    _ = try bench.submit(fixtures.InsertSlow, .{ .id = 1 }, second_ns);
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(process_id, (try expect_log(&bench, &.{.cancel_sent}))[0].process_id);
    _ = try bench.submit(fixtures.InsertSlow, .{ .id = 1 }, second_ns);
    bench.network.hosts[0].kind = .down;
    try bench.run_for(20 * second_ns);
    const entries = bench.log.entries[0..2];
    try testing.expectEqual(.connect, entries[0].kind.cancel_failed);
    try testing.expectEqual(.timeout, entries[1].kind.ended.cause);
    try bench.finish(0);
}

test "a server that does not roll back in time is no server without an answer" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    _ = try expect_log(&bench, &.{.opened});
    const transaction = try bench.begin(second_ns);
    _ = try bench.submit_in(transaction, fixtures.Select, .{}, second_ns);
    try bench.run_for(0);
    bench.network.sockets[0].is_silent = true;
    try bench.run_for(2 * second_ns + fixtures.config.cancel_wait_ns);
    try testing.expectEqual(.timeout, (try expect_log(&bench, &.{ .ended, .opened }))[0].kind.ended.cause);
    try bench.finish(1);
}

test "a server that became a standby ends a connection for that reason" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    _ = try expect_log(&bench, &.{.opened});
    _ = try bench.pool.submit_dynamic("INSERT read only", &.{}, &bench.within(second_ns), bench.network.now_ns);
    try bench.run_for(0);
    try testing.expectEqual(.retired, (try expect_log(&bench, &.{ .ended, .opened }))[0].kind.ended.cause);
    try bench.finish(0);
}

test "the log has what the server says between two requests, and in one" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    bench.network.hosts[0].options.interruption = "N\x00\x00\x00\x21SNOTICE\x00VNOTICE\x00C42P07\x00Mhi!\x00\x00";
    const handle = try bench.submit(fixtures.Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    var notices: usize = 0;
    for (bench.log.entries[0..bench.log.count]) |*entry| {
        if (entry.kind != .notice) continue;
        notices += 1;
        try testing.expectEqual(.notice, entry.kind.notice);
        try testing.expectEqual(.duplicate_table, entry.server.?.sqlstate);
        try testing.expectEqualStrings("hi!", entry.server.?.message());
    }
    // One comes before the end of the login, and the others come before the messages of an answer.
    try testing.expect(notices > 1 and notices + 1 == bench.log.count);
    try bench.finish(0);
}

test "a login that fails has the server's own words in the log" {
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = "wrong", .iterations_min = 1 } };
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.login = .{ .password = "pencil" };
    try bench.run_for(0);
    const entry = (try expect_log(&bench, &.{.start_failed}))[0];
    try testing.expectEqual(.server, entry.kind.start_failed.cause);
    try testing.expectEqual(null, entry.process_id);
    try testing.expectEqual(.invalid_password, entry.server.?.sqlstate);
    try testing.expectEqualStrings(bench.pool.status().last_failure.?.server.?.message, entry.server.?.message());
    try bench.finish(0);
}

test "a pool with no log runs as before" {
    const options = comptime options: {
        var changed = fixtures.small;
        changed.log_entries = 0;
        break :options changed;
    };
    var bench: pool_bench.Bench(options) = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.submit(fixtures.Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(0, bench.log.count);
    try testing.expectEqual(null, bench.pool.take_log());
    try bench.finish(0);
}
