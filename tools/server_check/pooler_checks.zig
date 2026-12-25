//! What works through a connection pooler that gives a session of the server to each transaction (docs/design.md §9, "Behind
//! a connection pooler"). The pooler has as many sessions as the pool has connections, and each one serves both.
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const loss_checks = @import("loss_checks.zig");
const nested_checks = @import("nested_checks.zig");
const request_checks = @import("request_checks.zig");
const statements = @import("statements.zig");
const Client = client_module.Client;
const testing = std.testing;

const rounds: usize = 20;
const connections: usize = 2;
/// Long enough for a statement to start at the server.
const start_ns: u64 = 200 * std.time.ns_per_ms;
/// A stop that takes longer than this did not stop the statement.
const stop_ns_max: u64 = 2 * std.time.ns_per_s;
const sleep_seconds: f64 = 60;
const tries_max: usize = 1000;

pub fn run(client: *Client) !void {
    for (request_checks.transaction_checks ++ nested_checks.transaction_checks ++ checks) |check| {
        check.run(client) catch |err| {
            std.debug.print("{s}: {t}\n", .{ check.name, err });
            return err;
        };
    }
}

const checks = [_]request_checks.Check{
    .{ .name = "a prepared statement runs on each session of the server", .run = move },
    .{ .name = "a deadline stops a statement", .run = deadline },
    .{ .name = "a cancel stops a statement, and not the next one", .run = cancel },
    .{ .name = "nobody knows whether a commit happened when the server dies in it", .run = lose_commit },
};

/// The pooler does not take the statement timeout that trompa sends when a program sets none.
pub fn run_refused(client: *Client) !void {
    const failure = try client.connect_failure();
    try testing.expectEqual(.server, failure.cause);
    try testing.expectEqual(.protocol_violation, failure.server.?.sqlstate);
    try testing.expect(std.mem.indexOf(u8, failure.server.?.message, "statement_timeout") != null);
}

/// A transaction holds one session of the server, so the same statement beside it runs on another one.
fn move(client: *Client) !void {
    for (0..rounds) |_| {
        const transaction = try client.inner.begin(.{ .timeout = client_module.request_timeout });
        const inside = try client.inner.submit_in(transaction, statements.Backend, .{}, client_module.options);
        const held = (try loss_checks.value_of(client, statements.Backend, inside)).?;
        try testing.expect(held != try client.read(statements.Backend, .{}));
        _ = try client.expect_done(try client.inner.commit(transaction, client_module.options), .committed);
    }
}

fn deadline(client: *Client) !void {
    const begin_ns = client.now_ns();
    const handle = try client.inner.submit(statements.Sleep, .{ .seconds = sleep_seconds }, .{ .timeout = .fromNanoseconds(start_ns) });
    _ = try client.expect_failure(handle, .deadline, .not_committed);
    try testing.expect(client.now_ns() - begin_ns < stop_ns_max);
}

fn cancel(client: *Client) !void {
    for (0..rounds) |_| {
        const begin_ns = client.now_ns();
        const handle = try client.submit(statements.Sleep, .{ .seconds = sleep_seconds });
        try client.wait(start_ns / rounds);
        try testing.expect(client.inner.cancel(handle));
        _ = try client.expect_failure(handle, .canceled, .not_committed);
        try testing.expect(client.now_ns() - begin_ns < stop_ns_max);
        // Nothing that comes later can end with the same cancel.
        for (0..connections) |_| _ = try client.read(statements.Backend, .{});
    }
}

/// The commit runs a trigger that sleeps. The error of the pooler says nothing of the commit.
fn lose_commit(client: *Client) !void {
    const handle = try client.submit(statements.SleepAtCommit, .{ .id = 101 });
    try loss_checks.wait_for_session(client, "PgSleep");
    try loss_checks.give_order(client.io, loss_checks.restart_order);
    try testing.expectEqual(trompa.Outcome.unknown, (try client.end_of(handle)).outcome());
    for (0..tries_max) |_| {
        const search = try client.submit(statements.HasItem, .{ .id = 101 });
        const found = try loss_checks.value_of(client, statements.HasItem, search) orelse continue;
        return testing.expect(!found);
    }
    return error.NoServer;
}
