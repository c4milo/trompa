//! What a request ends with, at a server that runs: errors, transactions, timeouts and cancels, each with its
//! outcome (docs/design.md §7) and with what the database then holds.
const std = @import("std");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_module = @import("client.zig");
const statements = @import("statements.zig");
const Client = client_module.Client;
const testing = std.testing;

/// Long enough for a statement to start at the server.
const start_ns: u64 = 200 * std.time.ns_per_ms;
/// A stop that takes longer than this did not stop the statement.
const stop_ns_max: u64 = 2 * std.time.ns_per_s;
const sleep_seconds: f64 = 60;
const rows_count: i64 = 200_000;
/// More than `message_bytes` of the pool.
const long_row_bytes: i32 = 100_000;

/// The configuration of the pool has this limit for each statement, so that one check sees it end.
pub const statement_timeout_ms: u32 = 3000;

pub const Check = struct { name: []const u8, run: *const fn (client: *Client) anyerror!void };
/// Those that need no session of their own.
pub const transaction_checks = [_]Check{
    .{ .name = "an error has its code and the names of its constraint and its table", .run = constraint_error },
    .{ .name = "a deferred check fails at the commit", .run = deferred_error },
    .{ .name = "a transaction commits, and another one rolls back", .run = transactions },
    .{ .name = "a statement after an error ends with the transaction", .run = failed_transaction },
    .{ .name = "a batch commits as a whole", .run = batch },
    .{ .name = "a script commits as a whole", .run = script },
    .{ .name = "a long result comes in parts that the program asks for", .run = manual_flow },
};
pub const checks = transaction_checks ++ [_]Check{
    .{ .name = "a row that is too long ends its request alone", .run = long_row },
    .{ .name = "a COPY is refused, and the session goes on", .run = copy },
    .{ .name = "the server ends a statement at its timeout", .run = server_timeout },
    .{ .name = "a cancel stops a statement, and the session goes on", .run = cancel },
    .{ .name = "a deadline stops a statement, and the session goes on", .run = deadline },
    .{ .name = "a commit whose wait for a standby is canceled has a warning", .run = standby_cancel },
    .{ .name = "a session that the server ends is replaced", .run = terminated },
};

fn insert(client: *Client, id: i64) !trompa.Handle {
    return client.submit(statements.InsertItem, .{ .id = id });
}

pub fn expect_item(client: *Client, id: i64, is_there: bool) !void {
    try testing.expectEqual(is_there, try client.read(statements.HasItem, .{ .id = id }));
}

fn constraint_error(client: *Client) !void {
    const done = try client.expect_done(try insert(client, 1), .committed);
    try testing.expectEqual(1, done.rows_affected);
    const failure = try client.expect_server_error(try insert(client, 1), .unique_violation);
    try testing.expect(failure.is_constraint("item_pkey"));
    try testing.expectEqualStrings("item", failure.table.?);
    try testing.expectEqualStrings("public", failure.schema.?);
    try testing.expectEqualStrings("Key (id)=(1) already exists.", failure.detail.?);
    _ = try client.expect_server_error(try client.submit_sql("SELECT nothing"), .undefined_column);
}

fn deferred_error(client: *Client) !void {
    _ = try client.expect_done(try client.submit(statements.InsertLater, .{ .id = 1 }), .committed);
    const failure = try client.expect_server_error(try client.submit(statements.InsertLater, .{ .id = 1 }), .unique_violation);
    try testing.expect(failure.is_constraint("later_once"));
    const transaction = try begin(client, .default);
    _ = try client.expect_done(try insert_in(client, transaction, 2), .in_transaction);
    const later = try client.inner.submit_in(transaction, statements.InsertLater, .{ .id = 1 }, client_module.options);
    _ = try client.expect_done(later, .in_transaction);
    _ = try client.expect_server_error(try client.inner.commit(transaction, client_module.options), .unique_violation);
    try expect_item(client, 2, false);
}

const Isolation = @FieldType(trompa_rotor.BeginOptions, "isolation");

pub fn begin(client: *Client, isolation: Isolation) !trompa.Transaction {
    return client.inner.begin(.{ .timeout = client_module.request_timeout, .isolation = isolation });
}

pub fn insert_in(client: *Client, transaction: trompa.Transaction, id: i64) !trompa.Handle {
    return client.inner.submit_in(transaction, statements.InsertItem, .{ .id = id }, client_module.options);
}

fn transactions(client: *Client) !void {
    const kept = try begin(client, .serializable);
    _ = try client.expect_done(try insert_in(client, kept, 10), .in_transaction);
    _ = try client.expect_done(try client.inner.commit(kept, client_module.options), .committed);
    const dropped = try begin(client, .repeatable_read);
    _ = try client.expect_done(try insert_in(client, dropped, 11), .in_transaction);
    _ = try client.expect_done(try client.inner.rollback(dropped, client_module.options), .not_committed);
    try expect_item(client, 10, true);
    try expect_item(client, 11, false);
}

fn failed_transaction(client: *Client) !void {
    const transaction = try begin(client, .default);
    const first = try insert_in(client, transaction, 12);
    const twice = try insert_in(client, transaction, 12);
    const after = try insert_in(client, transaction, 13);
    const end = try client.inner.commit(transaction, client_module.options);
    _ = try client.expect_done(first, .in_transaction);
    _ = try client.expect_server_error(twice, .unique_violation);
    _ = try client.expect_failure(after, .transaction_aborted, .not_committed);
    _ = try client.expect_failure(end, .transaction_aborted, .not_committed);
    try expect_item(client, 12, false);
    try expect_item(client, 13, false);
}

fn batch(client: *Client) !void {
    const Insert = statements.InsertItem;
    const good = try client.inner.submit_batch(.{ .{ Insert, .{ .id = 20 } }, .{ Insert, .{ .id = 21 } } }, client_module.options);
    const done = try client.expect_done(good, .committed);
    try testing.expectEqual(2, done.rows_affected);
    const bad = try client.inner.submit_batch(.{ .{ Insert, .{ .id = 22 } }, .{ Insert, .{ .id = 21 } } }, client_module.options);
    _ = try client.expect_server_error(bad, .unique_violation);
    try expect_item(client, 21, true);
    try expect_item(client, 22, false);
}

fn script(client: *Client) !void {
    const good = try client.inner.submit_script("INSERT INTO item VALUES (30); INSERT INTO item VALUES (31)", client_module.options);
    _ = try client.expect_done(good, .committed);
    const bad = try client.inner.submit_script("INSERT INTO item VALUES (32); INSERT INTO item VALUES (31)", client_module.options);
    _ = try client.expect_server_error(bad, .unique_violation);
    try expect_item(client, 31, true);
    try expect_item(client, 32, false);
}

fn manual_flow(client: *Client) !void {
    var options = client_module.options;
    options.flow = .manual;
    const handle = try client.inner.submit(statements.Numbers, .{ .count = rows_count }, options);
    var seen: i64 = 0;
    while (seen < rows_count) {
        const event = try client.next();
        if (event.kind != .rows) return error.EndedEarly;
        while (try event.kind.rows.next(statements.Numbers)) |row| {
            seen += 1;
            try testing.expectEqual(seen, row.value);
        }
        try testing.expect(client.inner.more(handle));
    }
    const done = try client.expect_done(handle, .committed);
    try testing.expectEqual(@as(u64, @intCast(rows_count)), done.rows_affected);
}

fn long_row(client: *Client) !void {
    const backend = try client.read(statements.Backend, .{});
    _ = try client.expect_failure(try client.submit(statements.LongRow, .{ .bytes = long_row_bytes }), .row_too_large, .committed);
    try testing.expectEqual(backend, try client.read(statements.Backend, .{}));
}

fn copy(client: *Client) !void {
    const backend = try client.read(statements.Backend, .{});
    _ = try client.expect_failure(try client.submit(statements.Copy, .{}), .copy, .committed);
    try testing.expectEqual(backend, try client.read(statements.Backend, .{}));
}

fn server_timeout(client: *Client) !void {
    _ = try client.expect_server_error(try client.submit(statements.Sleep, .{ .seconds = sleep_seconds }), .query_canceled);
}

/// Ends a statement that sleeps, and looks whether each session goes on.
fn stop(client: *Client, cause: trompa.Cause) !void {
    const sessions = try client.sessions();
    try end_sleep(client, null, cause);
    try testing.expectEqual(sessions, try client.sessions());
}

/// Cancels a statement that sleeps.
pub fn cancel_sleep(client: *Client) !void {
    try end_sleep(client, null, .canceled);
}

/// Stops a statement that sleeps, with a cancel or with its deadline, in a transaction or alone.
pub fn end_sleep(client: *Client, transaction: ?trompa.Transaction, cause: trompa.Cause) !void {
    const begin_ns = client.now_ns();
    const parameters: statements.Sleep.Parameters = .{ .seconds = sleep_seconds };
    const options: trompa_rotor.RequestOptions = .{ .timeout = if (cause == .deadline) .fromNanoseconds(start_ns) else client_module.request_timeout };
    const handle = if (transaction) |found| try client.inner.submit_in(found, statements.Sleep, parameters, options) else try client.inner.submit(statements.Sleep, parameters, options);
    if (cause == .canceled) {
        try client.wait(start_ns);
        try testing.expect(client.inner.cancel(handle));
    }
    _ = try client.expect_failure(handle, cause, .not_committed);
    try testing.expect(client.now_ns() - begin_ns < stop_ns_max);
}

fn cancel(client: *Client) !void {
    try stop(client, .canceled);
}

fn deadline(client: *Client) !void {
    try stop(client, .deadline);
}

/// Makes each commit wait for a standby that is not there.
pub fn set_standby(client: *Client, name: []const u8) !void {
    var text: [100]u8 = undefined;
    try client.execute(try std.fmt.bufPrint(&text, "ALTER SYSTEM SET synchronous_standby_names = '{s}'", .{name}));
    try client.execute("SELECT 1 FROM pg_reload_conf()");
    // Each session reads the file again when it next has nothing to do.
    try client.wait(start_ns);
}

/// A session over a Unix socket, and a cancel that finds it.
pub fn over_socket(client: *Client) !void {
    try testing.expect(try client.read(statements.IsOverSocket, .{}));
    try deadline(client);
}

fn standby_cancel(client: *Client) !void {
    try set_standby(client, "nobody");
    const handle = try insert(client, 40);
    try client.wait(start_ns);
    try testing.expect(client.inner.cancel(handle));
    const warning = switch (try client.end_of(handle)) {
        .done => |done| done.warning,
        .failed => |failure| failure.server,
    } orelse return error.NoWarning;
    try testing.expect(std.mem.startsWith(u8, warning.message, "canceling wait for synchronous replication"));
    try client.execute("SET synchronous_commit = local");
    try set_standby(client, "");
    try expect_item(client, 40, true);
}

fn terminated(client: *Client) !void {
    const backend = try client.read(statements.Backend, .{});
    const end = try client.end_of(try client.submit_sql("SELECT pg_terminate_backend(pg_backend_pid())::text AS value"));
    try testing.expectEqual(trompa.Outcome.unknown, end.outcome());
    try testing.expect(backend != try client.read(statements.Backend, .{}));
}

/// The time that a probe can take, and the time without a request after which it goes out.
pub const probe_wait_ns: u64 = 200 * std.time.ns_per_ms;
pub const idle_probe_ns: u64 = 100 * std.time.ns_per_ms;

/// A session whose probe has no answer is replaced. So the sessions stay the same only when the server answers.
pub fn idle(client: *Client) !void {
    const sessions = try client.sessions();
    try client.wait(std.time.ns_per_s);
    try testing.expectEqual(sessions, try client.sessions());
}
