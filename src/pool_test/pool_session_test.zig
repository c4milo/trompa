//! What each session of a pool starts with (docs/design.md §4, "Settings of a session").
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const ListeningBench = pool_bench.Bench(fixtures.listening);
const Insert = fixtures.Insert;
const second_ns = pool_bench.second_ns;

fn with_sql(sql: []const u8) pool_module.Config {
    var config = fixtures.config;
    config.session_sql = sql;
    return config;
}

/// The pool has no connection for this reason, and the server said this, or nothing.
fn expect_failure(bench: *Bench, cause: pool_module.ConnectCause, code: ?[]const u8) !void {
    const failure = bench.pool.status().last_failure orelse return error.NoFailure;
    try testing.expectEqual(cause, failure.cause);
    try testing.expectEqual(0, bench.pool.status().idle);
    const server = failure.server orelse return testing.expectEqual(null, code);
    try testing.expectEqualStrings(code.?, &server.sqlstate.to_text());
}

test "a setting goes to the server, and one that it refuses says why" {
    var config = fixtures.config;
    config.settings = &.{ .{ .name = "search_path", .value = "shop" }, .{ .name = "lock_timeout", .value = "2s" } };
    config.server_options = "-c geqo=off";
    for ([_]?[]const u8{ "search_path", "lock_timeout", "options", null }) |refused| {
        var bench: Bench = undefined;
        try bench.init(&config);
        bench.network.hosts[0].options.refused_setting = refused;
        try bench.run_for(0);
        if (refused != null) try expect_failure(&bench, .server, "42704") else try testing.expectEqual(1, bench.pool.status().idle);
        try bench.finish(0);
    }
}

test "each session runs its SQL once, before the first request, but for the one that listens" {
    const config = with_sql(fixtures.session_sql);
    var bench: ListeningBench = undefined;
    try bench.init(&config);
    const handle = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(fixtures.listening.connections, bench.network.database.notice_count);
    try testing.expect(bench.pool.status().is_listener_ready);
    // A session that takes the place of another one runs it too.
    bench.network.crash();
    try bench.run_for(second_ns);
    try testing.expectEqual(fixtures.listening.connections, bench.pool.status().idle);
    try testing.expectEqual(2 * fixtures.listening.connections, bench.network.database.notice_count);
    try bench.finish(0);
}

test "a session whose SQL fails takes no request, and the pool tries another one" {
    const cases = [_]struct { []const u8, ?[]const u8 }{ .{ fixtures.failing_session_sql, "58P01" }, .{ "BEGIN", null } };
    for (cases) |case| {
        const sql, const code = case;
        const config = with_sql(sql);
        var bench: Bench = undefined;
        try bench.init(&config);
        const handle = try bench.submit(Insert, .{ .id = 1 }, 5 * second_ns);
        try bench.run_for(0);
        try expect_failure(&bench, .session_sql, code);
        try testing.expectEqual(1, bench.sessions_started());
        try bench.run_for(5 * second_ns);
        try testing.expect(bench.sessions_started() > 5);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .not_committed }});
        try bench.finish(0);
    }
}

test "the SQL of a session has the time of the login" {
    const config = with_sql(fixtures.SelectSlow.description.sql);
    var bench: Bench = undefined;
    try bench.init(&config);
    try bench.run_for(config.startup_ns - 1);
    try testing.expectEqual(null, bench.pool.status().last_failure);
    try testing.expectEqual(1, bench.pool.status().starting);
    try bench.run_for(1);
    try expect_failure(&bench, .timeout, null);
    try bench.finish(0);
}

test "a session that ends during its SQL is a session that did not start" {
    const config = with_sql(fixtures.SelectSlow.description.sql);
    var bench: Bench = undefined;
    try bench.init(&config);
    try bench.run_for(second_ns);
    bench.network.crash();
    try bench.run_for(0);
    try expect_failure(&bench, .ended, null);
    // The log says it once.
    try testing.expectEqual(1, bench.log.count);
    try testing.expectEqual(.ended, bench.log.entries[0].kind.start_failed.cause);
    try bench.finish(0);
}

test "SQL that no connection can hold is refused at the start" {
    var bench: Bench = undefined;
    const config = with_sql("-" ** fixtures.small.output_bytes);
    try testing.expectError(error.TextsTooLong, bench.init(&config));
}
