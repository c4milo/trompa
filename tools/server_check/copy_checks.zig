//! COPY at a server that runs: loads and copies in both directions, how each one ends, and what the database then
//! holds (docs/design.md §4, "COPY").
const std = @import("std");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_module = @import("client.zig");
const request_checks = @import("request_checks.zig");
const statements = @import("statements.zig");
const Check = request_checks.Check;
const Client = client_module.Client;
const End = client_module.End;
const testing = std.testing;

const options: trompa_rotor.CopyOptions = .{ .timeout = client_module.request_timeout };
/// Long enough for the server to begin with a COPY.
const start_ns: u64 = 200 * std.time.ns_per_ms;
/// More events than a COPY of `rows_count` rows has.
const events_max: usize = 100_000;
const rows_count: usize = 200_000;
/// So few bytes at one event that a line of the data lies in several.
const piece_bytes: usize = 7;

pub const checks = [_]Check{
    .{ .name = "a load fills a column of each type", .run = each_type },
    .{ .name = "a load has many rows", .run = many_rows },
    .{ .name = "a load whose types are not those of the table sends no row", .run = wrong_type },
    .{ .name = "a load whose table is not there fails", .run = no_table },
    .{ .name = "a row that breaks a constraint fails its load", .run = constraint_error },
    .{ .name = "a trigger that fails before the first row fails the load, and the session goes on", .run = trigger_error },
    .{ .name = "a cancel stops a load that waits for rows, and the session goes on", .run = cancel_load },
    .{ .name = "a deadline stops a load that waits for rows, and the session goes on", .run = deadline_load },
    .{ .name = "a load whose session ends changes nothing", .run = terminated_load },
    .{ .name = "a COPY takes CSV and gives it back", .run = csv },
    .{ .name = "a COPY whose data is wrong fails", .run = wrong_csv },
    .{ .name = "a long COPY comes in parts that the program asks for", .run = manual_flow },
    .{ .name = "a cancel stops a COPY from the server, and the session goes on", .run = cancel_copy },
    .{ .name = "a load belongs to a transaction", .run = transactions },
};

const Loaded = trompa.Load("loaded", struct { id: i64, name: ?[]const u8 = "a name", at: ?trompa.Timestamp = .infinity });

/// Gives `count` rows to a load, and returns its end.
fn load(client: *Client, handle: trompa.Handle, comptime S: type, count: usize, row_of: *const fn (index: usize) S.Row) !End {
    var next: usize = 0;
    for (0..events_max) |_| {
        const writer = switch (try next_of(client, handle)) {
            .copy_writable => |writer| writer,
            .end => |end| return end,
            .copy_data => return error.UnexpectedData,
        };
        while (next < count and try writer.put(S, row_of(next))) next += 1;
        if (next == count) writer.finish();
    }
    return error.Stuck;
}

const Next = union(enum) { copy_writable: *trompa.CopyWriter, copy_data: *trompa.CopyReader, end: End };

fn next_of(client: *Client, handle: trompa.Handle) !Next {
    const event = try client.next();
    if (event.handle != handle) return error.OtherRequest;
    return switch (event.kind) {
        .copy_writable => |writer| .{ .copy_writable = writer },
        .copy_data => |reader| .{ .copy_data = reader },
        .done => |done| .{ .end = .{ .done = done } },
        .failed => |failure| .{ .end = .{ .failed = failure } },
        .rows, .listening, .notification => error.UnexpectedEvent,
    };
}

/// Loads `count` rows with the numbers from 0 into `loaded`.
fn load_numbers(client: *Client, copy_options: trompa_rotor.CopyOptions, count: usize) !End {
    return load(client, try client.inner.submit_load(Loaded, copy_options), Loaded, count, numbered);
}

fn numbered(index: usize) Loaded.Row {
    return .{ .id = @intCast(index) };
}

fn expect_loaded(client: *Client, count: usize) !void {
    try testing.expectEqual(@as(i64, @intCast(count)), try client.read(statements.CountLoaded, .{}));
}

fn empty(client: *Client) !void {
    try client.execute("DELETE FROM loaded");
}

const Mood = enum { sad, ok };
const uuid: trompa.Uuid = .{ .bytes = "0123456789abcdef".* };
const host: trompa.Inet = .host(.{ .family = .ipv4, .bytes = .{ 192, 168, 1, 5 } ++ .{0} ** 12 });

const EachType = trompa.Load("each_type", struct {
    id: i16,
    @"a bool": ?bool = null,
    n4: ?i32 = null,
    o: ?u32 = null,
    f4: ?f32 = null,
    f8: ?f64 = null,
    n: ?trompa.Numeric = null,
    t: ?[]const u8 = null,
    b: ?trompa.Bytes = null,
    u: ?trompa.Uuid = null,
    d: ?trompa.Date = null,
    c: ?trompa.Time = null,
    ts: ?trompa.LocalTimestamp = null,
    tz: ?trompa.Timestamp = null,
    i: ?trompa.Interval = null,
    a: ?trompa.Inet = null,
    j: ?trompa.Json = null,
    jb: ?trompa.Jsonb = null,
    m: ?Mood = null,
    ns: ?[]const ?i64 = null,
    ts2: ?[]const ?[]const u8 = null,
});

const each_type_rows = [_]EachType.Row{
    .{ .id = 1 },
    .{
        .id = 2,
        .@"a bool" = true,
        .n4 = -4,
        .o = 5,
        .f4 = 0.5,
        .f8 = -0.25,
        .n = .{ .coefficient = -199, .scale = 2 },
        .t = "\\N",
        .b = .{ .bytes = "\x00\xff" },
        .u = uuid,
        .d = .{ .unix_days = 0 },
        .c = .{ .microseconds = 1 },
        .ts = .{ .microseconds = 0 },
        .tz = .{ .unix_microseconds = 0 },
        .i = .{ .days = 2 },
        .a = host,
        .j = .{ .text = "[1]" },
        .jb = .{ .text = "[2]" },
        .m = .ok,
        .ns = &.{ 1, null },
        .ts2 = &.{ "x", null },
    },
};
/// What the server says of the second row.
const each_type_text = "2|t|-4|5|0.5|-0.25|-1.99|\\N|\\x00ff|30313233-3435-3637-3839-616263646566|1970-01-01|00:00:00.000001|" ++
    "1970-01-01 00:00:00|1970-01-01 00:00:00+00|2 days|192.168.1.5|[1]|[2]|ok|{1,NULL}|{x,NULL}";

fn each_type_row(index: usize) EachType.Row {
    return each_type_rows[index];
}

fn each_type(client: *Client) !void {
    const handle = try client.inner.submit_load(EachType, options);
    const done = try client_module.check_done(try load(client, handle, EachType, each_type_rows.len, each_type_row), .committed);
    try testing.expectEqual(each_type_rows.len, done.rows_affected);
    try testing.expect(try client.read(statements.IsEachType, .{ .id = 2, .text = each_type_text }));
    // Each column of the first row is null, and `concat_ws` leaves those out.
    try testing.expect(try client.read(statements.IsEachType, .{ .id = 1, .text = "1" }));
}

fn many_rows(client: *Client) !void {
    const done = try client_module.check_done(try load_numbers(client, options, rows_count), .committed);
    try testing.expectEqual(rows_count, done.rows_affected);
    try expect_loaded(client, rows_count);
    try testing.expectEqual(rows_count * (rows_count - 1) / 2, @as(usize, @intCast(try client.read(statements.SumLoaded, .{}))));
    try empty(client);
}

const WrongType = trompa.Load("loaded", struct { id: i64, at: i64 });

fn wrong_type(client: *Client) !void {
    const sessions = try client.read(statements.Sessions, .{});
    const handle = try client.inner.submit_load(WrongType, options);
    _ = try client.expect_failure(handle, .type_mismatch, .not_committed);
    try testing.expectEqual(sessions, try client.read(statements.Sessions, .{}));
}

const NoTable = trompa.Load("nowhere", struct { id: i64 });

fn no_table(client: *Client) !void {
    _ = try client.expect_server_error(try client.inner.submit_load(NoTable, options), .undefined_table);
}

fn twice(index: usize) Loaded.Row {
    return .{ .id = @intCast(index / 2) };
}

fn constraint_error(client: *Client) !void {
    const handle = try client.inner.submit_load(Loaded, options);
    const failure = try client_module.check_server_error(try load(client, handle, Loaded, 10, twice), .unique_violation);
    try testing.expect(failure.is_constraint("loaded_pkey"));
    try expect_loaded(client, 0);
}

const Refusing = trompa.Load("refusing", struct { id: i64 });

fn refused(index: usize) Refusing.Row {
    return .{ .id = @intCast(index) };
}

fn trigger_error(client: *Client) !void {
    const sessions = try client.read(statements.Sessions, .{});
    // One load gives its rows at once, and the other one has none.
    for ([_]usize{ rows_count, 0 }) |count| {
        const handle = try client.inner.submit_load(Refusing, options);
        const failure = try client_module.check_server_error(try load(client, handle, Refusing, count, refused), .raise_exception);
        try testing.expectEqualStrings("no rows today", failure.message);
    }
    try testing.expectEqual(sessions, try client.read(statements.Sessions, .{}));
}

/// Starts a load that has given one row, and has no other one now.
fn start_load(client: *Client, timeout: std.Io.Duration) !trompa.Handle {
    const handle = try client.inner.submit_load(Loaded, .{ .timeout = timeout });
    const first = try next_of(client, handle);
    if (first != .copy_writable) return error.NoWriter;
    try testing.expect(try first.copy_writable.put(Loaded, numbered(0)));
    if (try next_of(client, handle) != .copy_writable) return error.NoWriter;
    return handle;
}

fn cancel_load(client: *Client) !void {
    try client.wait_for_sessions();
    const sessions = try client.read(statements.Sessions, .{});
    const handle = try start_load(client, client_module.request_timeout);
    try client.wait(start_ns);
    try testing.expect(client.inner.cancel(handle));
    _ = try client.expect_failure(handle, .canceled, .not_committed);
    try expect_loaded(client, 0);
    try testing.expectEqual(sessions, try client.read(statements.Sessions, .{}));
}

fn deadline_load(client: *Client) !void {
    try client.wait_for_sessions();
    const sessions = try client.read(statements.Sessions, .{});
    const handle = try start_load(client, .fromNanoseconds(start_ns));
    _ = try client.expect_failure(handle, .deadline, .not_committed);
    try expect_loaded(client, 0);
    try testing.expectEqual(sessions, try client.read(statements.Sessions, .{}));
}

fn terminated_load(client: *Client) !void {
    const handle = try start_load(client, client_module.request_timeout);
    // The other session ends the one of the load. Its answer can come before the end of the load or after it.
    const end = try client.submit_sql("SELECT pg_terminate_backend(pid)::text FROM pg_stat_activity WHERE query LIKE 'COPY loaded%'");
    var ended: usize = 0;
    for (0..events_max) |_| {
        const event = try client.next();
        switch (event.kind) {
            .rows => continue,
            .copy_writable, .copy_data, .listening, .notification => return error.UnexpectedEvent,
            .done => if (event.handle != end) return error.LoadedAnyway,
            .failed => |failure| {
                if (event.handle != handle) return error.OtherRequest;
                try testing.expectEqual(trompa.Outcome.not_committed, failure.outcome);
            },
        }
        ended += 1;
        if (ended == 2) break;
    }
    try expect_loaded(client, 0);
}

const csv_text = "id,name,at\n1,\"a, \"\"b\"\"\",\n2,\"two\nlines\",1970-01-01 00:00:00+00\n3,\u{1f418},infinity\n";

/// Gives the text in small parts to a COPY.
fn give_text(client: *Client, handle: trompa.Handle, text: []const u8) !End {
    var given: usize = 0;
    for (0..events_max) |_| {
        const writer = switch (try next_of(client, handle)) {
            .copy_writable => |writer| writer,
            .end => |end| return end,
            .copy_data => return error.UnexpectedData,
        };
        given += try writer.write(text[given..@min(text.len, given + piece_bytes)]);
        if (given == text.len) writer.finish();
    }
    return error.Stuck;
}

fn csv(client: *Client) !void {
    const from = try client.inner.submit_copy("COPY loaded FROM STDIN (FORMAT csv, HEADER)", options);
    const loaded = try client_module.check_done(try give_text(client, from, csv_text), .committed);
    try testing.expectEqual(3, loaded.rows_affected);

    const to = try client.inner.submit_copy("COPY (SELECT * FROM loaded ORDER BY id) TO STDOUT (FORMAT csv, HEADER)", options);
    var buffer: [2 * csv_text.len]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const done = while (true) switch (try next_of(client, to)) {
        .copy_data => |reader| while (reader.next()) |line| try writer.writeAll(line),
        .end => |end| break try client_module.check_done(end, .committed),
        .copy_writable => return error.UnexpectedWriter,
    };
    try testing.expectEqual(3, done.rows_affected);
    try testing.expectEqualStrings(csv_text, writer.buffered());
    try empty(client);
}

fn wrong_csv(client: *Client) !void {
    const sessions = try client.read(statements.Sessions, .{});
    const from = try client.inner.submit_copy("COPY loaded (id) FROM STDIN (FORMAT csv)", options);
    const failure = try client_module.check_server_error(try give_text(client, from, "1\nmany\n3\n"), .invalid_text_representation);
    try testing.expectEqualStrings("invalid input syntax for type bigint: \"many\"", failure.message);
    try expect_loaded(client, 0);
    try testing.expectEqual(sessions, try client.read(statements.Sessions, .{}));
}

fn manual_flow(client: *Client) !void {
    var manual = options;
    manual.flow = .manual;
    const handle = try client.inner.submit_copy("COPY (SELECT generate_series(1, 200000)) TO STDOUT", manual);
    var seen: usize = 0;
    var parts: usize = 0;
    const done = while (true) switch (try next_of(client, handle)) {
        .copy_data => |reader| {
            while (reader.next()) |line| {
                seen += 1;
                try testing.expectEqual(seen, try std.fmt.parseInt(usize, std.mem.trimEnd(u8, line, "\n"), 10));
            }
            parts += 1;
            try testing.expect(client.inner.more(handle));
        },
        .end => |end| break try client_module.check_done(end, .committed),
        .copy_writable => return error.UnexpectedWriter,
    };
    try testing.expectEqual(rows_count, seen);
    try testing.expectEqual(rows_count, done.rows_affected);
    try testing.expect(parts > 1);
}

fn cancel_copy(client: *Client) !void {
    try client.wait_for_sessions();
    const sessions = try client.read(statements.Sessions, .{});
    const handle = try client.inner.submit_copy("COPY (SELECT pg_sleep(60)) TO STDOUT", options);
    try client.wait(start_ns);
    try testing.expect(client.inner.cancel(handle));
    _ = try client.expect_failure(handle, .canceled, .not_committed);
    try testing.expectEqual(sessions, try client.read(statements.Sessions, .{}));
}

fn transactions(client: *Client) !void {
    for ([_]bool{ true, false }) |is_kept| {
        const transaction = try client.inner.begin(.{ .timeout = client_module.request_timeout });
        const Insert = statements.InsertItem;
        const first = try client.inner.submit_in(transaction, Insert, .{ .id = 50 }, client_module.options);
        const loading = try client.inner.submit_load(Loaded, .{ .timeout = client_module.request_timeout, .transaction = transaction });
        const last = try client.inner.submit_in(transaction, Insert, .{ .id = 51 }, client_module.options);
        _ = try client.expect_done(first, .in_transaction);
        _ = try client_module.check_done(try load(client, loading, Loaded, 10, numbered), .in_transaction);
        _ = try client.expect_done(last, .in_transaction);
        // A rollback stops what has not run, so it comes last.
        const end = if (is_kept) try client.inner.commit(transaction, client_module.options) else try client.inner.rollback(transaction, client_module.options);
        _ = try client.expect_done(end, if (is_kept) .committed else .not_committed);
        try expect_loaded(client, if (is_kept) 10 else 0);
        try testing.expectEqual(is_kept, try client.read(statements.HasItem, .{ .id = 51 }));
        try empty(client);
        try client.execute("DELETE FROM item WHERE id IN (50, 51)");
    }
}
