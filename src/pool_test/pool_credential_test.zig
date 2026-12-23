//! A pool that asks for its password or its token: once, and only when it needs one (docs/design.md §10).
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Trusted = @import("trusted.zig").Trusted;
const Bench = pool_bench.Bench(fixtures.small);
const WideBench = pool_bench.Bench(fixtures.wide);
const TokenForm = pool_module.TokenForm;
const second_ns = fixtures.second_ns;

const forms = [_]TokenForm{ .oauth, .password_in_clear_text };
const right: []const u8 = "new.token";
const wrong: []const u8 = "old.token";

fn server_token(form: TokenForm) sim.server_token.Options {
    return .{ .form = if (form == .oauth) .oauth else .password, .text = right };
}

/// Starts a pool whose servers ask for a token, and that has none.
fn start(bench: anytype, trusted: *Trusted, form: TokenForm) !void {
    try trusted.load(.good);
    var config = fixtures.config;
    trusted.configure(&config);
    config.auth = .{ .token = .{ .form = form } };
    try bench.init(&config);
    trusted.serve(&bench.network);
    for (&bench.network.hosts) |*host| host.options.token = server_token(form);
}

test "the pool asks once for a token, and each request waits for it" {
    for (forms) |form| {
        var trusted: Trusted = undefined;
        var bench: WideBench = undefined;
        try start(&bench, &trusted, form);
        const handle = try bench.submit(fixtures.Select, .{}, 9 * second_ns);
        try bench.run_for(3 * second_ns);
        try testing.expectEqual(1, bench.record.asks);
        try testing.expect(bench.pool.status().wants_credential and bench.pool.status().starting == 0);
        try testing.expectEqual(0, bench.sessions_started());
        try bench.expect_finals(&.{});
        try bench.pool.set_token(right, null);
        try testing.expect(!bench.pool.status().wants_credential);
        try bench.run_for(second_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
        try testing.expectEqual(fixtures.wide.connections, bench.pool.status().idle);
        try testing.expectEqual(1, bench.record.asks);
        try bench.finish(0);
        try testing.expect(std.mem.allEqual(u8, &bench.pool.internal.credential, 0));
    }
}

test "a pool that has a token does not ask, and one that waits has nothing to do" {
    var trusted: Trusted = undefined;
    var bench: Bench = undefined;
    try start(&bench, &trusted, .oauth);
    try bench.pool.set_token(right, null);
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(0, bench.record.asks);
    try bench.finish(0);
    try start(&bench, &trusted, .oauth);
    const handle = try bench.submit(fixtures.Select, .{}, second_ns);
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .not_committed }});
    try testing.expectEqual(null, bench.pool.deadline());
    try bench.finish(0);
    // A pool that closes waits for nothing, and keeps no token that comes late.
    try testing.expect(!bench.pool.status().wants_credential);
    try bench.pool.set_token(right, null);
    try testing.expect(std.mem.allEqual(u8, &bench.pool.internal.credential, 0));
}

test "a token whose time is over is asked for at the next login, and the sessions go on" {
    var trusted: Trusted = undefined;
    var bench: Bench = undefined;
    try start(&bench, &trusted, .oauth);
    try bench.pool.set_token(right, bench.network.now_ns + 10 * second_ns);
    try bench.run_for(20 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(0, bench.record.asks);
    bench.network.session_of(1).crash();
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.record.asks);
    try testing.expectEqual(1, bench.sessions_started());
    try bench.pool.set_token(right, bench.network.now_ns + 10 * second_ns);
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    // Before its time is over, another login shows it again.
    bench.network.session_of(2).crash();
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(1, bench.record.asks);
    try bench.finish(0);
}

test "a token that the server refuses is asked for again after the backoff" {
    for (forms) |form| {
        var trusted: Trusted = undefined;
        var bench: Bench = undefined;
        try start(&bench, &trusted, form);
        try bench.pool.set_token(wrong, null);
        try bench.run_for(2 * second_ns);
        try testing.expectEqual(1, bench.record.asks);
        try testing.expectEqual(1, bench.sessions_started());
        const status = bench.pool.status();
        try testing.expect(status.wants_credential and status.last_failure.?.cause == .server);
        if (form == .oauth) {
            try testing.expectEqualStrings(sim.constants.token_demand, status.token_demand.?);
        } else {
            try testing.expectEqual(null, status.token_demand);
        }
        const failed = bench.log.entries[0];
        const wait_ns = failed.kind.start_failed.retry_wait_ns;
        try testing.expect(wait_ns > 0 and bench.record.asked_at_ns >= failed.at_ns + wait_ns);
        try bench.pool.set_token(right, null);
        try testing.expectEqual(null, bench.pool.status().token_demand);
        try bench.run_for(second_ns);
        try testing.expectEqual(1, bench.pool.status().idle);
        try bench.finish(0);
    }
}

test "a login that ends late does not drop the token that came after it started" {
    var trusted: Trusted = undefined;
    var bench: Bench = undefined;
    try start(&bench, &trusted, .oauth);
    try bench.pool.set_token(wrong, null);
    try bench.run_until_shown();
    try bench.pool.set_token(right, null);
    try bench.run_for(3 * second_ns);
    try testing.expectEqual(2, bench.sessions_started());
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(0, bench.record.asks);
    try bench.finish(0);
}

test "a server that refuses the user before it asks says nothing of the token" {
    var trusted: Trusted = undefined;
    var bench: Bench = undefined;
    try start(&bench, &trusted, .oauth);
    bench.network.hosts[0].options.token.?.fault = .refuses_first;
    try bench.pool.set_token(right, null);
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(.invalid_authorization_specification, bench.pool.status().last_failure.?.server.?.sqlstate);
    try testing.expectEqual(0, bench.record.asks);
    bench.network.hosts[0].options.token.?.fault = .none;
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "the pool asks for a password that its configuration does not have" {
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = null, .iterations_min = 1 } };
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.login = .{ .password = right };
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.record.asks);
    try bench.pool.set_password(wrong);
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(2, bench.record.asks);
    try bench.pool.set_password(right);
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a pool takes only what its login shows" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    try testing.expectError(error.LoginTakesNoPassword, bench.pool.set_password(right));
    try testing.expectError(error.LoginTakesNoToken, bench.pool.set_token(right, null));
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = right } };
    try bench.init(&config);
    try testing.expectError(error.LoginTakesNoToken, bench.pool.set_token(right, null));
    var trusted: Trusted = undefined;
    try start(&bench, &trusted, .oauth);
    try testing.expectError(error.LoginTakesNoPassword, bench.pool.set_password(right));
    try testing.expectError(error.InvalidToken, bench.pool.set_token("new token", null));
    try testing.expectError(error.TokenTooLong, bench.pool.set_token("a" ** (fixtures.token_bytes + 1), null));
}

test "the longest token goes out whole" {
    const longest = "a" ** fixtures.token_bytes;
    for (forms) |form| {
        var trusted: Trusted = undefined;
        var bench: Bench = undefined;
        try start(&bench, &trusted, form);
        bench.network.hosts[0].options.token.?.text = longest;
        try bench.pool.set_token(longest, null);
        try bench.run_for(second_ns);
        try testing.expectEqual(1, bench.pool.status().idle);
        try bench.finish(0);
    }
}
