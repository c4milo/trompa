//! Queries that a program polls: their results, their failures and their stop.
const std = @import("std");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_program = @import("client_program.zig");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const testing = std.testing;
const Client = client_program.Client;

const Rules = struct {
    pub const Error = error{ Canceled, Refused, Late, NotOnStandby, OddItem };

    pub fn error_of(failure: *const trompa.Failure) Error {
        return switch (failure.cause) {
            .canceled => error.Canceled,
            .deadline => error.Late,
            else => error.Refused,
        };
    }

    pub fn warning_error_of(_: *const trompa.ServerError) ?Error {
        return error.NotOnStandby;
    }
};
const Queries = trompa_rotor.PolledQueries(Client, Rules);

fn id_of(row: *const fixtures.Select.Row) Queries.Error!i64 {
    return row.id;
}

fn refused_id(_: *const fixtures.Select.Row) Queries.Error!i64 {
    return error.OddItem;
}

fn slow_id(row: *const fixtures.SelectSlow.Row) Queries.Error!i64 {
    return row.id;
}

fn nothing(_: anytype) Queries.Error!void {}

const Items = Queries.Many(fixtures.Select, i64, id_of);
const Slow = Queries.One(fixtures.SelectSlow, i64, slow_id);
const Insert = Queries.One(fixtures.Insert, void, insert_record);
const ItemAfterInsert = Queries.OneAfter(fixtures.Insert, fixtures.Select, i64, id_of);
const ItemsAfterItems = Queries.OneAfter(fixtures.Select, fixtures.Insert, void, insert_record);

fn insert_record(row: *const fixtures.Insert.Row) Queries.Error!void {
    return nothing(row);
}

threadlocal var program: client_program.ClientProgram = undefined;
threadlocal var client: Client = undefined;

fn start() !void {
    try program.init();
    try client.init(program.client_options());
}

/// Polls the query as its program does: once, and then after the event that wakes it.
fn result_of(query: anytype, wake_token: u64) !@TypeOf(query.*).WaitResult {
    if (query.wait_poll()) |result| return result;
    for (0..limits.ticks_max) |_| {
        const event = try program.next(.{&client}, &client);
        switch (Queries.take(&event)) {
            .taken => try testing.expect(query.wait_poll() == null),
            .ended => |token| {
                try testing.expectEqual(wake_token, token);
                return query.wait_poll().?;
            },
            .other => return error.OtherEvent,
        }
    }
    return error.Stuck;
}

test "a page has the rows that fit, and says whether there are more" {
    try start();
    for ([_]usize{ 1, 2, 3 }, [_]usize{ 1, 2, 2 }, [_]bool{ true, false, false }) |size, count, is_more| {
        var records: [3]i64 = @splat(0);
        var query: Items = .init(&client, .{}, .{ .token = 9 }, records[0..size]);
        const page = try (try result_of(&query, 9));
        try testing.expectEqual(trompa_rotor.Page{ .count = count, .is_more = is_more }, page);
        try testing.expectEqualSlices(i64, constants.item_ids[0..count], records[0..count]);
        try testing.expectEqual(0, records[2]);
    }
    try program.deinit(.{&client});
}

test "a query of one row has it, has none, or fails at the second one" {
    try start();
    var insert: Insert = .init(&client, .{ .text = "a" }, .{ .token = 1 });
    try testing.expectEqual(null, try (try result_of(&insert, 1)));
    // The first statement gives two rows, which no query of one row could have.
    var after: ItemsAfterItems = .init(&client, .{}, .{ .text = "b" }, .{ .token = 2 });
    try testing.expectEqual(null, try (try result_of(&after, 2)));
    var second: ItemAfterInsert = .init(&client, .{ .text = "c" }, .{}, .{ .token = 3 });
    try testing.expectError(error.SecondRow, try result_of(&second, 3));
    try testing.expectEqual(3, program.server.database.committed[fixtures.insert_place]);
    try program.deinit(.{&client});
}

test "a row that the program refuses fails its query" {
    try start();
    var records: [2]i64 = undefined;
    var query: Queries.Many(fixtures.Select, i64, refused_id) = .init(&client, .{}, .{}, &records);
    try testing.expectError(error.OddItem, try result_of(&query, 0));
    try program.deinit(.{&client});
}

test "a query that was stopped ends, whether it ran or not" {
    try start();
    var early: Slow = .init(&client, .{}, .{});
    early.wait_stop();
    try testing.expectError(error.Stopped, early.wait_poll().?);
    var running: Slow = .init(&client, .{}, .{ .token = 4 });
    try testing.expectEqual(null, running.wait_poll());
    const start_ns = client_program.now_ns();
    running.wait_stop();
    try testing.expectEqual(null, running.wait_poll());
    try testing.expectError(error.Stopped, try result_of(&running, 4));
    // The timeout of the query is longer.
    try testing.expect(client_program.now_ns() - start_ns < constants.request_ns);
    // A stop after the end changes nothing.
    var ended: Insert = .init(&client, .{ .text = "a" }, .{});
    _ = try (try result_of(&ended, 0));
    ended.wait_stop();
    try testing.expectEqual(null, try ended.wait_poll().?);
    try program.deinit(.{&client});
}

test "the program's rules name each failure, and what no server saw has its own name" {
    try start();
    var late: Slow = .init(&client, .{}, .{ .timeout = .fromMilliseconds(30) });
    try testing.expectError(error.Late, try result_of(&late, 0));
    var warned: Queries.One(fixtures.InsertStandby, void, standby_record) = .init(&client, .{}, .{});
    try testing.expectEqual(null, warned.wait_poll());
    try program.wait_for_commit(.{&client}, fixtures.standby_place);
    try testing.expect(client.cancel(warned.internal.pending.handle));
    try testing.expectError(error.NotOnStandby, try result_of(&warned, 0));
    // Each place for a request is in use. The last event holds its own until the next `take`.
    try testing.expectEqual(null, client.take());
    var running: [constants.client_requests + 1]Slow = @splat(.init(&client, .{}, .{}));
    for (running[0..constants.client_requests]) |*query| try testing.expectEqual(null, query.wait_poll());
    try testing.expectError(error.QueueFull, running[constants.client_requests].wait_poll().?);
    try program.deinit(.{&client});
}

fn standby_record(row: *const fixtures.InsertStandby.Row) Queries.Error!void {
    return nothing(row);
}

test "an event of the program's own request is left to the program" {
    try start();
    _ = try client.submit(fixtures.Insert, .{ .text = "a" }, .{ .token = 5 });
    const event = try program.next(.{&client}, &client);
    try testing.expectEqual(.other, Queries.take(&event));
    try testing.expectEqual(5, event.token);
    try program.deinit(.{&client});
}
