//! How the connections of a pool take part in a cancel, and how they and the pool end (docs/design.md §8 and §9).
const std = @import("std");
const testing = std.testing;
const fixtures = @import("fixtures.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const Trusted = @import("trusted.zig").Trusted;
const second_ns = pool_bench.second_ns;

const Select = fixtures.Select;
const Insert = fixtures.Insert;
const InsertSlow = fixtures.InsertSlow;

test "a request that ends while its cancel waits for a connection frees its own" {
    var bench: pool_bench.Bench(fixtures.wide) = undefined;
    try bench.start(&fixtures.config);
    const first = try bench.submit(InsertSlow, .{ .id = 1 }, fixtures.slow_ns - 3 * second_ns / 2);
    const second = try bench.submit(InsertSlow, .{ .id = 1 }, fixtures.slow_ns - second_ns / 10);
    try bench.run_for(second_ns);
    const third = try bench.submit(fixtures.SelectSlow, .{}, 2 * fixtures.slow_ns);
    try bench.run_for(0);
    // The one connection for a cancel gets no answer, up to half a second after the end of the second statement.
    bench.network.hosts[0].kind = .mute;
    try bench.run_for(fixtures.slow_ns - second_ns - second_ns / 20);
    bench.network.hosts[0].kind = .up;
    try bench.run_for(second_ns / 5);
    const last = try bench.submit(Insert, .{ .id = 1 }, second_ns / 5);
    try bench.run_for(second_ns / 5);
    try bench.expect_finals(&.{
        .{ .handle = first, .cause = .deadline, .outcome = .unknown },
        .{ .handle = second, .outcome = .committed },
        .{ .handle = last, .outcome = .committed },
    });
    try testing.expect(bench.pool.cancel(third, bench.network.now_ns));
    try bench.finish(0);
}

test "a connection that closed starts again while its cancel still waits" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
    try bench.run_for(second_ns / 2);
    bench.network.hosts[0].kind = .mute;
    try bench.run_for(second_ns);
    bench.network.hosts[0].kind = .up;
    try bench.run_for(second_ns / 2);
    // The server never answers the cancel, whose connection waits up to 2 seconds.
    const behind = try bench.submit(Insert, .{ .id = 1 }, second_ns / 2);
    try bench.run_for(second_ns / 2);
    try bench.expect_finals(&.{
        .{ .handle = handle, .cause = .deadline, .outcome = .unknown },
        .{ .handle = behind, .outcome = .committed },
    });
    try testing.expect(bench.pool.internal.connections[1].phase == .open);
    // The end of the cancel changes nothing for the new session.
    try bench.run_for(2 * second_ns);
    try testing.expect(bench.sessions_started() == 3 and bench.network.terminate_count == 0);
    try bench.finish(0);
}

test "a connection whose cancel can still act runs nothing more" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, fixtures.slow_ns - second_ns / 10);
    const behind = try bench.submit(Insert, .{ .id = 1 }, 2 * fixtures.slow_ns);
    try bench.run_for(second_ns);
    // The server takes the cancel, and its answer is lost. The statement ends before the cancel acts.
    bench.network.faults.crash = 1;
    bench.network.faults.cancel_ns_max = limits.cancel_ns_max;
    try bench.run_for(fixtures.slow_ns - second_ns - second_ns / 10);
    bench.network.faults.crash = 0;
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{ .{ .handle = handle, .outcome = .committed }, .{ .handle = behind, .outcome = .committed } });
    // The first session, the one with the cancel, and the one that ran the next request.
    try testing.expectEqual(3, bench.sessions_started());
    try testing.expectEqual(1, bench.network.terminate_count);
    try bench.finish(0);
}

test "a pool closes a request that waits for its cancel, while the program keeps rows of it" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const handle = try bench.submit(Select, .{}, second_ns);
    try bench.run_untaken(0);
    try testing.expect(bench.pool.take().?.kind == .rows);
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    bench.pool.close(bench.network.now_ns);
    try bench.run_untaken(2 * second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .closed, .outcome = .unknown }});
    try testing.expect(bench.pool.closed());
}

test "an old connection leaves in time when the socket takes no bytes" {
    var bench: Bench = undefined;
    var config = fixtures.config;
    config.connection_age_ns = fixtures.short_age_ns;
    config.idle_probe_ns = 2 * fixtures.short_age_ns;
    try bench.start(&config);
    const socket = &bench.network.sockets[0];
    socket.is_silent = true;
    socket.is_full = true;
    const began_ns = bench.network.now_ns;
    // The driver sleeps until the pool's next time, so the pool must have one.
    for (0..constants.many) |_| {
        if (bench.sessions_started() > 1) break;
        _ = try bench.network.step(began_ns + 2 * config.connection_age_ns);
        // The time to close starts with the Terminate.
        if (socket.send != null) try testing.expectEqual(.closing, bench.pool.internal.connections[0].phase);
    }
    try testing.expect(bench.network.now_ns - began_ns <= config.connection_age_ns + 2 * second_ns);
    try bench.finish(0);
}

test "a connection whose question gets no answer leaves in time when the socket takes no bytes" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var config = fixtures.config;
    trusted.configure(&config);
    var bench: Bench = undefined;
    try bench.init(&config);
    trusted.serve(&bench.network);
    try bench.run_for(0);
    const socket = &bench.network.sockets[0];
    socket.is_silent = true;
    try bench.run_for(config.idle_probe_ns);
    socket.is_full = true;
    try bench.run_for(config.probe_wait_ns);
    // The end of the TLS session is on its way.
    try testing.expectEqual(.closing, bench.pool.internal.connections[0].phase);
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a connection that is gone before its transaction told its position waits for nothing" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(second_ns);
    const inside = try bench.submit_in(transaction, InsertSlow, .{ .id = 1 }, second_ns);
    var options = bench.within(second_ns);
    options.wants_position = true;
    const end = try bench.pool.commit(transaction, &options, bench.network.now_ns);
    try bench.run_untaken(0);
    bench.network.crash();
    // The program has not taken the end of the statement when nothing is left of the stream.
    try bench.run_untaken(0);
    try testing.expectEqual(.closed, bench.pool.internal.connections[0].phase);
    try testing.expect(try bench.take_events());
    try bench.expect_finals(&.{
        .{ .handle = inside, .cause = .connection, .outcome = .unknown },
        .{ .handle = end, .cause = .connection, .outcome = .unknown },
    });
    bench.pool.close(bench.network.now_ns);
    try bench.run_for(0);
    try testing.expectEqual(null, bench.pool.deadline());
    try bench.finish(0);
}

test "a pool closes in time when the socket takes no bytes" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const socket = &bench.network.sockets[0];
    socket.is_silent = true;
    socket.is_full = true;
    const handle = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    bench.pool.close(bench.network.now_ns);
    try bench.run_for(0);
    // The server cannot run a statement that it only prepares.
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .closed, .outcome = .not_committed }});
    try testing.expect(bench.pool.closed());
    // An idle connection sends Terminate, and does not wait for ever.
    try bench.start(&fixtures.config);
    socket.is_silent = true;
    socket.is_full = true;
    bench.pool.close(bench.network.now_ns);
    try bench.run_for(second_ns / 2);
    try testing.expect(!bench.pool.closed());
    try bench.run_for(second_ns / 2);
    try testing.expect(bench.pool.closed());
    try bench.finish(0);
}

test "a cancel ends a manual flow while the program reads its rows" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    var options = bench.within(5 * second_ns);
    options.flow = .manual;
    const handle = try bench.pool.submit(Select, .{}, &options, bench.network.now_ns);
    try bench.run_untaken(0);
    const event = bench.pool.take().?;
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    // The rows are valid until the next event.
    try testing.expectEqual(1, (try event.kind.rows.next(Select)).?.id);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "the connection goes on after a cancel, whichever answer comes first" {
    for (0..constants.few * constants.few) |seed| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        bench.network.draw = .init(seed);
        bench.network.faults.is_random = true;
        const handle = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
        try bench.run_for(2 * second_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .not_committed }});
        // One session for the pool, and one for the cancel.
        try testing.expectEqual(2, bench.sessions_started());
        try testing.expectEqual(1, bench.pool.status().idle);
        try bench.finish(0);
    }
}

test "the end of the pool ends each request" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const running = try bench.submit(InsertSlow, .{ .id = 1 }, 5 * second_ns);
    const waiting = try bench.submit(Insert, .{ .id = 1 }, 5 * second_ns);
    const transaction = try bench.begin(5 * second_ns);
    const behind = try bench.submit_in(transaction, Insert, .{ .id = 1 }, 5 * second_ns);
    const other = try bench.begin(5 * second_ns);
    const end = try bench.commit(other, 5 * second_ns);
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{.{ .handle = end, .outcome = .committed }});
    bench.pool.close(bench.network.now_ns);
    bench.pool.close(bench.network.now_ns);
    const last = try bench.commit(transaction, 5 * second_ns);
    try bench.run_for(second_ns);
    try testing.expect(bench.pool.closed());
    try bench.expect_finals(&.{
        .{ .handle = waiting, .cause = .closed, .outcome = .not_committed },
        .{ .handle = behind, .cause = .closed, .outcome = .not_committed },
        .{ .handle = last, .cause = .closed, .outcome = .not_committed },
        .{ .handle = running, .cause = .closed, .outcome = .unknown },
    });
    try testing.expectEqual(null, bench.pool.deadline());
    try bench.finish(0);
}

test "a pool that starts can close" {
    for ([_]@FieldType(@import("network.zig").Host, "kind"){ .up, .down, .silent }) |kind| {
        for (0..limits.opening_steps_max) |steps| {
            var bench: Bench = undefined;
            try bench.init(&fixtures.config);
            bench.network.hosts[0].kind = kind;
            for (0..steps) |_| _ = try bench.network.step(bench.network.now_ns + second_ns / 10);
            try bench.finish(0);
        }
    }
}
