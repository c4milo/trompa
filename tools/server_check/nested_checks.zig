//! Transactions inside a transaction, at a server that runs, each with its outcome (docs/design.md §7, "Nested
//! transactions") and with what the database then holds. The items have numbers from 10,000, which no other check uses.
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const request_checks = @import("request_checks.zig");
const statements = @import("statements.zig");
const Check = request_checks.Check;
const Client = client_module.Client;
const Transaction = trompa.Transaction;
const testing = std.testing;
const begin = request_checks.begin;
const expect_item = request_checks.expect_item;
const insert_in = request_checks.insert_in;
const options = client_module.options;

/// Each open transaction holds one of the requests of the pool.
const depth = 5;

/// Those that work through a pooler that gives a session to each transaction.
pub const transaction_checks = [_]Check{
    .{ .name = "a transaction inside another one commits with it", .run = commits },
    .{ .name = "an error undoes the transaction inside alone", .run = failure },
    .{ .name = "an error at the commit undoes the transaction inside alone", .run = late_failure },
    .{ .name = "a rollback undoes the transaction inside alone", .run = rolls_back },
    .{ .name = "a rollback of the outer transaction undoes both", .run = outer_rolls_back },
    .{ .name = "transactions lie deep inside each other", .run = deep },
};
pub const checks = transaction_checks ++ [_]Check{
    .{ .name = "a cancel undoes the transaction inside alone", .run = canceled },
    .{ .name = "a deadline undoes the transaction inside alone", .run = late },
};

fn commits(client: *Client) !void {
    const outer = try begin(client, .default);
    const inner = try client.inner.begin_in(outer);
    _ = try client.expect_done(try insert_in(client, inner, 10_050), .in_transaction);
    try testing.expectError(error.NestedTransactionOpen, client.inner.commit(outer, options));
    const inner_end = try client.inner.commit(inner, options);
    _ = try client.expect_done(inner_end, .in_transaction);
    _ = try client.expect_done(try insert_in(client, outer, 10_051), .in_transaction);
    try expect_item(client, 10_050, false);
    _ = try client.expect_done(try client.inner.commit(outer, options), .committed);
    try expect_item(client, 10_050, true);
    try expect_item(client, 10_051, true);
}

/// Ends the outer transaction, whose items 1 and 4 above `first` are its own. Those between them are of the one inside.
fn expect_outer(client: *Client, outer: Transaction, first: i64) !void {
    _ = try client.expect_done(try insert_in(client, outer, first + 3), .in_transaction);
    _ = try client.expect_done(try client.inner.commit(outer, options), .committed);
    for ([_]bool{ true, false, false, true }, 0..) |is_there, index| {
        try expect_item(client, first + @as(i64, @intCast(index)), is_there);
    }
}

fn failure(client: *Client) !void {
    const outer = try begin(client, .default);
    _ = try client.expect_done(try insert_in(client, outer, 10_060), .in_transaction);
    const inner = try client.inner.begin_in(outer);
    const kept = try insert_in(client, inner, 10_061);
    const twice = try insert_in(client, inner, 10_060);
    const behind = try insert_in(client, inner, 10_062);
    const inner_end = try client.inner.commit(inner, options);
    _ = try client.expect_done(kept, .in_transaction);
    _ = try client.expect_server_error(twice, .unique_violation);
    _ = try client.expect_failure(behind, .transaction_aborted, .not_committed);
    _ = try client.expect_failure(inner_end, .transaction_aborted, .not_committed);
    try expect_outer(client, outer, 10_060);
}

/// The commit of a transaction inside another one looks at no deferred check. That of the outer one does.
fn late_failure(client: *Client) !void {
    _ = try client.expect_done(try client.submit(statements.InsertLater, .{ .id = 10_070 }), .committed);
    const outer = try begin(client, .default);
    const inner = try client.inner.begin_in(outer);
    _ = try client.expect_done(try insert_in(client, inner, 10_070), .in_transaction);
    const later = try client.inner.submit_in(inner, statements.InsertLater, .{ .id = 10_070 }, options);
    _ = try client.expect_done(later, .in_transaction);
    _ = try client.expect_done(try client.inner.commit(inner, options), .in_transaction);
    _ = try client.expect_server_error(try client.inner.commit(outer, options), .unique_violation);
    try expect_item(client, 10_070, false);
}

fn rolls_back(client: *Client) !void {
    const outer = try begin(client, .default);
    _ = try client.expect_done(try insert_in(client, outer, 10_080), .in_transaction);
    const inner = try client.inner.begin_in(outer);
    _ = try client.expect_done(try insert_in(client, inner, 10_081), .in_transaction);
    _ = try client.expect_done(try insert_in(client, inner, 10_082), .in_transaction);
    _ = try client.expect_done(try client.inner.rollback(inner, options), .not_committed);
    try expect_outer(client, outer, 10_080);
}

fn outer_rolls_back(client: *Client) !void {
    const outer = try begin(client, .default);
    _ = try client.expect_done(try insert_in(client, outer, 10_090), .in_transaction);
    const inner = try client.inner.begin_in(outer);
    _ = try client.expect_done(try insert_in(client, inner, 10_091), .in_transaction);
    _ = try client.expect_done(try client.inner.rollback(outer, options), .not_committed);
    try testing.expectError(error.TransactionEnded, insert_in(client, inner, 10_092));
    for (10_090..10_093) |id| try expect_item(client, @intCast(id), false);
}

/// Every second one is undone, and all that is in it.
fn deep(client: *Client) !void {
    var open: [depth]Transaction = undefined;
    for (&open, 0..) |*transaction, index| {
        transaction.* = if (index == 0) try begin(client, .default) else try client.inner.begin_in(open[index - 1]);
        _ = try client.expect_done(try insert_in(client, transaction.*, @intCast(10_100 + index)), .in_transaction);
    }
    _ = try client.expect_done(try client.inner.commit(open[4], options), .in_transaction);
    _ = try client.expect_done(try client.inner.rollback(open[3], options), .not_committed);
    _ = try client.expect_done(try client.inner.commit(open[2], options), .in_transaction);
    _ = try client.expect_done(try client.inner.commit(open[1], options), .in_transaction);
    _ = try client.expect_done(try client.inner.commit(open[0], options), .committed);
    for ([_]bool{ true, true, true, false, false }, 0..) |is_there, index| {
        try expect_item(client, @intCast(10_100 + index), is_there);
    }
}

fn canceled(client: *Client) !void {
    try stop_inside(client, .canceled, 10_110);
}

fn late(client: *Client) !void {
    try stop_inside(client, .deadline, 10_120);
}

/// Stops a statement that sleeps inside the inner transaction.
fn stop_inside(client: *Client, cause: trompa.Cause, first: i64) !void {
    const outer = try begin(client, .default);
    _ = try client.expect_done(try insert_in(client, outer, first), .in_transaction);
    const inner = try client.inner.begin_in(outer);
    _ = try client.expect_done(try insert_in(client, inner, first + 1), .in_transaction);
    try request_checks.end_sleep(client, inner, cause);
    _ = try client.expect_failure(try client.inner.commit(inner, options), .transaction_aborted, .not_committed);
    try expect_outer(client, outer, first);
}
