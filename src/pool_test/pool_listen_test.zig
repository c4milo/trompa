//! What a program learns of the channels that it listens to (docs/design.md §4, "LISTEN and NOTIFY").
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.listening);
const Handle = pool_module.Handle;
const second_ns = pool_bench.second_ns;

const listener: usize = fixtures.listening.connections;

fn listen(bench: *Bench, channel: usize) !Handle {
    return bench.pool.listen(fixtures.channels[channel], &.{}, bench.network.now_ns);
}

fn notify(bench: *Bench, channel: usize) void {
    fixtures.notify(&bench.network.database, channel);
}

/// Starts the pool, which listens to the first channel.
fn start(bench: *Bench, config: *const pool_module.Config) !Handle {
    try bench.start(config);
    const handle = try listen(bench, 0);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = handle }});
    return handle;
}

/// The program stops it, and learns that alone.
fn expect_stops(bench: *Bench, handle: Handle) !void {
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{});
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .canceled, .outcome = .not_committed }});
    try testing.expect(!bench.pool.cancel(handle, bench.network.now_ns));
}

test "a program receives its channels, and no other one" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    const first = try listen(&bench, 0);
    const second = try listen(&bench, 1);
    try testing.expect(!bench.pool.status().is_listener_ready);
    try bench.run_for(0);
    try testing.expect(bench.pool.status().is_listener_ready);
    try bench.record.expect_listen_events(&.{ .{ .handle = first }, .{ .handle = second } });
    try testing.expect(bench.pool.more(first));
    for ([_]usize{ 1, 2, 0 }) |channel| notify(&bench, channel);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{ .{ .handle = second, .notice = 0 }, .{ .handle = first, .notice = 2 } });
    try testing.expectEqual(0, bench.record.finals_count);
    try bench.finish(0);
    try bench.expect_finals(&.{ .{ .handle = first, .cause = .closed, .outcome = .not_committed }, .{ .handle = second, .cause = .closed, .outcome = .not_committed } });
}

test "the pool says that it receives once its session has started" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    bench.network.is_quiet = false;
    for (0..limits.rounds_max) |_| {
        if (bench.pool.status().is_listener_ready) break;
        _ = try bench.network.step(bench.network.now_ns);
    }
    const session = bench.network.sockets[listener].session.?;
    try testing.expectEqual(.ready, bench.network.sessions[session].server.phase);
    try bench.finish(0);
}

test "each other request goes on while the pool listens" {
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config);
    // A session of the program's own requests can listen too, and nobody receives it.
    const script = try bench.pool.submit_script("LISTEN \"" ++ fixtures.channels[0] ++ "\"", &bench.within(second_ns), bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = script, .outcome = .committed }});
    const write = try bench.submit(fixtures.Insert, .{ .id = 1 }, second_ns);
    notify(&bench, 0);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = handle, .notice = 0 }});
    try bench.expect_finals(&.{.{ .handle = write, .outcome = .committed }});
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "the server waits while the program does not take a notification" {
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config);
    for (0..3) |_| notify(&bench, 0);
    try bench.run_untaken(0);
    const event = bench.pool.take().?;
    try testing.expectEqualStrings(fixtures.payloads[0], event.kind.notification.payload);
    try testing.expect(bench.pool.internal.connections[listener].stash != null);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{ .{ .handle = handle, .notice = 1 }, .{ .handle = handle, .notice = 2 } });
    try bench.finish(0);
}

test "a new session listens again, and the program learns it" {
    var bench: Bench = undefined;
    const first = try start(&bench, &fixtures.config);
    const second = try listen(&bench, 1);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = second }});
    bench.network.crash();
    notify(&bench, 0);
    try bench.run_for(second_ns);
    try bench.record.expect_listen_events(&.{ .{ .handle = first }, .{ .handle = second } });
    notify(&bench, 0);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = first, .notice = 1 }});
    try bench.finish(0);
}

test "a session that says nothing more is lost, and the next one listens" {
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config);
    bench.network.sockets[listener].is_silent = true;
    try bench.run_for(fixtures.config.idle_probe_ns - 1);
    try bench.record.expect_listen_events(&.{});
    try bench.run_for(fixtures.config.probe_wait_ns + second_ns);
    try bench.record.expect_listen_events(&.{.{ .handle = handle }});
    // The LISTEN itself gets no answer.
    bench.network.sockets[listener].is_silent = true;
    const other = try listen(&bench, 1);
    try bench.run_for(fixtures.config.probe_wait_ns + second_ns);
    try bench.record.expect_listen_events(&.{ .{ .handle = handle }, .{ .handle = other } });
    try bench.finish(0);
}

test "the session that listens has no age" {
    var bench: Bench = undefined;
    _ = try start(&bench, &fixtures.config);
    try testing.expectEqual(2, bench.sessions_started());
    try bench.run_for(2 * fixtures.config.connection_age_ns);
    try testing.expect(bench.sessions_started() > 2);
    try bench.record.expect_listen_events(&.{});
    try bench.finish(0);
}

test "a program stops one channel, and can listen to it again" {
    var bench: Bench = undefined;
    const first = try start(&bench, &fixtures.config);
    const second = try listen(&bench, 1);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = second }});
    try expect_stops(&bench, first);
    for ([_]usize{ 0, 1 }) |channel| notify(&bench, channel);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = second, .notice = 1 }});
    const again = try listen(&bench, 0);
    try bench.run_for(0);
    notify(&bench, 0);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{ .{ .handle = again }, .{ .handle = again, .notice = 2 } });
    try testing.expect(bench.pool.cancel(again, bench.network.now_ns));
    try bench.run_untaken(0);
    try testing.expectEqual(again, bench.pool.take().?.handle);
    _ = try listen(&bench, 0);
    try bench.finish(0);
}

test "a program stops a channel before it receives it" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    try expect_stops(&bench, try listen(&bench, 0));
    // The LISTEN is on its way.
    const sent = try listen(&bench, 0);
    try bench.send_waiting();
    try expect_stops(&bench, sent);
    // The program has not taken the event.
    const untaken = try listen(&bench, 0);
    try bench.run_untaken(0);
    try expect_stops(&bench, untaken);
    const last = try listen(&bench, 0);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = last }});
    notify(&bench, 0);
    try bench.run_untaken(0);
    try expect_stops(&bench, last);
    // No connection carries a cancel.
    try testing.expectEqual(2, bench.sessions_started());
    try bench.finish(0);
}

test "a channel that waits for its UNLISTEN ends when the session is lost" {
    var bench: Bench = undefined;
    const first = try start(&bench, &fixtures.config);
    bench.network.sockets[listener].is_silent = true;
    const second = try listen(&bench, 1);
    try bench.run_for(0);
    for (0..2) |_| try testing.expect(bench.pool.cancel(first, bench.network.now_ns));
    try bench.run_for(0);
    try bench.expect_finals(&.{});
    bench.network.hosts[0].kind = .down;
    bench.network.sockets[listener].is_silent = false;
    bench.network.crash();
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = first, .cause = .canceled, .outcome = .not_committed }});
    bench.network.hosts[0].kind = .up;
    try bench.run_for(second_ns);
    try bench.record.expect_listen_events(&.{.{ .handle = second }});
    try bench.finish(0);
}

test "a channel that the program stopped ends when the session is lost" {
    for ([_]bool{ false, true }) |is_crash| {
        var bench: Bench = undefined;
        const handle = try start(&bench, &fixtures.config);
        bench.network.sockets[listener].is_silent = true;
        try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
        try bench.run_for(0);
        try bench.expect_finals(&.{});
        try testing.expectError(error.AlreadyListening, listen(&bench, 0));
        bench.network.sockets[listener].is_silent = !is_crash;
        if (is_crash) bench.network.crash();
        try bench.run_for(fixtures.config.probe_wait_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = .canceled, .outcome = .not_committed }});
        try bench.record.expect_listen_events(&.{});
        try bench.finish(0);
    }
}

test "a channel that no session can have is refused" {
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config);
    for ([_][]const u8{ "", "a\x00b", "\xff", "a" ** 64 }) |name| {
        try testing.expectError(error.InvalidChannel, bench.pool.listen(name, &.{}, bench.network.now_ns));
    }
    try testing.expectError(error.AlreadyListening, listen(&bench, 0));
    const longest = try bench.pool.listen("\"" ** 63, &.{}, bench.network.now_ns);
    try bench.run_for(0);
    try bench.record.expect_listen_events(&.{.{ .handle = longest }});
    for (0..fixtures.listening.requests) |_| {
        _ = bench.submit(fixtures.InsertSlow, .{ .id = 1 }, second_ns) catch break;
    }
    try testing.expectError(error.QueueFull, listen(&bench, 1));
    try expect_stops(&bench, handle);
    bench.pool.close(bench.network.now_ns);
    try testing.expectError(error.Closed, listen(&bench, 0));
    try bench.finish(0);
}

test "a standby refuses a LISTEN, and the program learns why" {
    var bench: Bench = undefined;
    var config = fixtures.config;
    config.require = .any;
    try bench.init(&config);
    bench.network.hosts[0].options.is_standby = true;
    const handle = try listen(&bench, 0);
    try bench.run_untaken(0);
    const failed = bench.pool.take().?;
    try testing.expectEqual(handle, failed.handle);
    try testing.expectEqual(.server, failed.kind.failed.cause);
    try testing.expectEqual(.read_only_sql_transaction, failed.kind.failed.server.?.sqlstate);
    try bench.run_for(0);
    try testing.expect(bench.pool.status().is_listener_ready);
    try bench.finish(0);
}

test "a primary that became a standby is lost, and the next session listens" {
    var bench: Bench = undefined;
    const first = try start(&bench, &fixtures.config);
    const session = bench.network.sockets[listener].session.?;
    bench.network.sessions[session].server.options.is_standby = true;
    const second = try listen(&bench, 1);
    try bench.run_for(second_ns);
    try bench.record.expect_listen_events(&.{ .{ .handle = second }, .{ .handle = first } });
    try bench.finish(0);
}
