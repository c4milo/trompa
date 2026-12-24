//! Queries that a program polls, at a server that runs (docs/design.md §4, "Queries to poll").
const std = @import("std");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_module = @import("client.zig");
const statements = @import("statements.zig");
const Check = @import("request_checks.zig").Check;
const Client = client_module.Client;
const testing = std.testing;

pub const checks = [_]Check{
    .{ .name = "a page of a long result has the rows that fit", .run = page },
    .{ .name = "a query runs after another statement, in its transaction", .run = after_statement },
    .{ .name = "the rules of the program name an error of the server", .run = refused },
    .{ .name = "a stop ends a query at the server", .run = stopped },
};

const Rules = struct {
    pub const Error = error{ IsThere, Failed };

    pub fn error_of(failure: *const trompa.Failure) Error {
        const server = failure.server orelse return error.Failed;
        return if (server.is_constraint("item_pkey")) error.IsThere else error.Failed;
    }

    pub fn warning_error_of(_: *const trompa.ServerError) ?Error {
        return null;
    }
};
const Queries = trompa_rotor.PolledQueries(@FieldType(Client, "inner"), Rules);

const page_rows: usize = 10;
/// The answer has many messages of the server.
const rows_count: i64 = 100_000;
const token: u64 = 1;
/// No other check has this row.
const item_id: i64 = 7001;
const sleep_seconds: f64 = 60;
const start_ns: u64 = 200 * std.time.ns_per_ms;
const stop_ns_max: u64 = 2 * std.time.ns_per_s;
const events_max: usize = 10_000;

fn number_of(row: *const statements.Numbers.Row) Queries.Error!i64 {
    return row.value;
}

fn is_there(row: *const statements.HasItem.Row) Queries.Error!bool {
    return row.value;
}

fn seconds_of(row: *const statements.Sleep.Row) Queries.Error!i64 {
    return row.value;
}

const Numbers = Queries.Many(statements.Numbers, i64, number_of);
const InsertThenRead = Queries.OneAfter(statements.InsertItem, statements.HasItem, bool, is_there);
const Sleep = Queries.One(statements.Sleep, i64, seconds_of);

fn result_of(client: *Client, query: anytype) !@TypeOf(query.*).WaitResult {
    for (0..events_max) |_| {
        if (query.wait_poll()) |result| return result;
        const event = try client.next();
        try testing.expect(Queries.take(&event) != .other);
    }
    return error.Stuck;
}

fn page(client: *Client) !void {
    var records: [page_rows]i64 = undefined;
    // A query takes its rows as they come, whatever flow the program asks for.
    var query: Numbers = .init(&client.inner, .{ .count = rows_count }, .{ .token = token, .flow = .manual }, &records);
    const found = try (try result_of(client, &query));
    try testing.expectEqual(trompa_rotor.Page{ .count = page_rows, .is_more = true }, found);
    for (records, 1..) |record, expected| try testing.expectEqual(@as(i64, @intCast(expected)), record);
}

fn after_statement(client: *Client) !void {
    var query: InsertThenRead = .init(&client.inner, .{ .id = item_id }, .{ .id = item_id }, .{ .token = token });
    try testing.expectEqual(true, try (try result_of(client, &query)));
}

fn refused(client: *Client) !void {
    var query: InsertThenRead = .init(&client.inner, .{ .id = item_id }, .{ .id = item_id }, .{ .token = token });
    try testing.expectError(error.IsThere, try result_of(client, &query));
}

fn stopped(client: *Client) !void {
    var query: Sleep = .init(&client.inner, .{ .seconds = sleep_seconds }, .{ .token = token });
    try testing.expectEqual(null, query.wait_poll());
    try client.wait(start_ns);
    const began_ns = client.now_ns();
    query.wait_stop();
    try testing.expectError(error.Stopped, try result_of(client, &query));
    try testing.expect(client.now_ns() - began_ns < stop_ns_max);
}
