//! A copy of a table that starts at the place of a new slot, and the changes after it, against a real server (docs/design.md §4,
//! "A first copy"). The program learns the table from the server, and the table changes all the time.
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const testing = std.testing;

pub const Client = client_module.ClientOf(.{ .statements = &.{ Difference, SnapshotProcess, CountSenders }, .connections = 3, .requests = 64, .replicates_any_table = true });

/// The rows that only one of the two tables has.
const Difference = trompa.Statement(
    \\SELECT count(*) AS value FROM (
    \\  (SELECT moving::text FROM moving EXCEPT ALL SELECT moved::text FROM moved)
    \\  UNION ALL (SELECT moved::text FROM moved EXCEPT ALL SELECT moving::text FROM moving)
    \\) AS rows
, struct {}, struct { value: i64 });
const SnapshotProcess = trompa.Statement("SELECT pid AS value FROM pg_stat_activity WHERE backend_type = 'walsender'", struct {}, struct { value: i32 });
const CountSenders = trompa.Statement("SELECT count(*) AS value FROM pg_stat_activity WHERE backend_type = 'walsender'", struct {}, struct { value: i64 });

const tables =
    \\CREATE TYPE copied_mood AS ENUM ('sad', 'so ''so''', 'ok');
    \\CREATE DOMAIN size AS int4 CHECK (value > 0);
    \\CREATE TABLE moving (id int8 PRIMARY KEY, mood copied_mood, size size, note text, at timestamptz, ratio float8, wait interval, tags text[]);
    \\ALTER TABLE moving ALTER note SET STORAGE EXTERNAL;
    \\CREATE TABLE moved (LIKE moving INCLUDING ALL);
    \\CREATE PUBLICATION moving FOR TABLE moving;
    \\INSERT INTO moving SELECT n, 'ok', n + 1, repeat('x', CASE WHEN n % 100 = 0 THEN 9000 ELSE 5 END), now(), 1.0 / (n + 1), n * '1 hour'::interval, ARRAY['a', NULL, n::text] FROM generate_series(0, 4999) AS n;
;
const columns = [_]struct { []const u8, []const u8 }{
    .{ "id", "int8" },        .{ "mood", "copied_mood" }, .{ "size", "size" },     .{ "note", "text" },
    .{ "at", "timestamptz" }, .{ "ratio", "float8" },     .{ "wait", "interval" }, .{ "tags", "text[]" },
};
/// What a role can have, and what must not reach a session of the replication.
const role_settings =
    \\ALTER ROLE app SET datestyle = 'SQL, DMY';
    \\ALTER ROLE app SET intervalstyle = 'sql_standard';
    \\ALTER ROLE app SET extra_float_digits = -5;
    \\ALTER ROLE app SET idle_in_transaction_session_timeout = '200ms';
    \\ALTER ROLE app SET idle_session_timeout = '200ms';
    \\ALTER ROLE app SET lock_timeout = '200ms';
    \\DO $$BEGIN
    \\  IF current_setting('server_version_num')::int >= 170000 THEN ALTER ROLE app SET transaction_timeout = '200ms'; END IF;
    \\END$$;
;
const role_reset = "ALTER ROLE app RESET ALL";
const longer_than_idle_ns: u64 = 700 * std.time.ns_per_ms;
const slot = "first_copy";
const drop_slot = "SELECT pg_drop_replication_slot('first_copy')";
const events_max: usize = 100_000;
const end_read_ns: u64 = 20 * std.time.ns_per_ms;
const end_reads_max: usize = 500;
const sql_bytes_max: usize = 1024;

pub fn run(client: *Client) !void {
    try client.execute_script(tables);
    const checks = .{
        .{ "a copy at the slot and the changes after it make the same table", copy_and_follow },
        .{ "a snapshot is lost with its session", lose_snapshot },
        .{ "a slot has a name of its own", make_twice },
    };
    inline for (checks) |check| check[1](client) catch |err| {
        std.debug.print("{s}: {t}\n", .{ check[0], err });
        return err;
    };
}

fn make_slot(client: *Client) !trompa.Handle {
    return client.inner.make_slot(.{ .slot = slot, .publication = "moving", .timeout = client_module.request_timeout });
}

const Snapshot = struct {
    position: trompa.Position,
    sql: [128]u8,
    len: usize,

    fn wait_for(client: *Client, handle: trompa.Handle) !Snapshot {
        const event = try client.next();
        if (event.handle != handle or event.kind != .slot_made) return error.UnexpectedEvent;
        const made = event.kind.slot_made;
        var snapshot: Snapshot = .{ .position = made.position, .sql = undefined, .len = 0 };
        snapshot.len = (try std.fmt.bufPrint(&snapshot.sql, "SET TRANSACTION SNAPSHOT '{s}'", .{made.snapshot})).len;
        return snapshot;
    }
};

fn execute_in(client: *Client, transaction: trompa.Transaction, sql: []const u8) !void {
    _ = try client.expect_done(try client.inner.submit_dynamic_in(transaction, sql, &.{}, client_module.options), .in_transaction);
}

fn copy_and_follow(client: *Client) !void {
    try client.wait_for_sessions();
    try client.execute_script(role_settings);
    // The server makes no slot while a transaction that writes is open.
    const writes = try client.inner.begin(.{});
    try execute_in(client, writes, "INSERT INTO moving VALUES (10001, 'sad', 1)");
    const making = try make_slot(client);
    try client.wait(longer_than_idle_ns);
    try execute_in(client, writes, "UPDATE moving SET size = 2 WHERE id = 10001");
    const commit = try client.inner.commit(writes, client_module.options);
    // Either of the two can come first.
    const first = try client.next();
    if (first.handle == making) return error.SlotBeforeCommit;
    try testing.expect(first.handle == commit and first.kind == .done);
    const snapshot = try Snapshot.wait_for(client, making);
    try client.wait(longer_than_idle_ns);
    try client.execute("DELETE FROM moving WHERE id < 10");

    const reads = try client.inner.begin(.{ .isolation = .repeatable_read });
    try execute_in(client, reads, snapshot.sql[0..snapshot.len]);
    try testing.expect(client.inner.cancel(making));
    _ = try client.expect_failure(making, .canceled, .committed);
    try client.execute("UPDATE moving SET size = size + 1, id = id + 20000 WHERE id BETWEEN 100 AND 103");
    try execute_in(client, reads, "INSERT INTO moved SELECT * FROM moving");
    _ = try client.expect_done(try client.inner.commit(reads, client_module.options), .committed);
    try testing.expect(try client.read(Difference, .{}) > 0);

    var follower: Follower = .{ .client = client, .handle = undefined };
    follower.handle = try client.inner.replicate(.{ .slot = slot, .publication = "moving", .after = snapshot.position });
    try follower.apply_until(2);
    try testing.expectEqual(0, try client.read(Difference, .{}));
    const row = "INSERT INTO moving VALUES (30001, 'so ''so''', 7, 'it''s', '2026-02-03 04:05:06.789+00', 0.1::float8 + 0.2, '1 day 02:03:04', '{a,NULL,\"b c\"}')";
    const changes = [_][]const u8{
        row,
        // The long note does not come. Later, the server describes the table that changed.
        "UPDATE moving SET size = 99 WHERE id = 200",
        "UPDATE moving SET note = NULL, id = 30200 WHERE id = 200",
        "ALTER TABLE moving ADD CHECK (id >= 0); DELETE FROM moving WHERE id = 300",
        "TRUNCATE moving; " ++ row,
    };
    for (changes, 1..) |sql, count| {
        try follower.execute(sql);
        try follower.apply_until(2 + count);
        try testing.expectEqual(0, try client.read(Difference, .{}));
    }
    try testing.expectEqualStrings("30001|so 'so'|7|it's|2026-02-03 04:05:06.789+00|0.30000000000000004|1 day 02:03:04|{a,NULL,\"b c\"}|", follower.last[0..follower.last_len]);
    try testing.expect(follower.unchanged > 0 and follower.described > 1);
    try testing.expect(client.inner.cancel(follower.handle));
    _ = try client.expect_failure(follower.handle, .canceled, .not_committed);
    try client.execute(role_reset);
    try drop(client);
}

/// Waits until the last session has let go of its slot and of its snapshot. The client learns of the end before the server does
/// both, and the server leaves `pg_stat_activity` after them: `before_shmem_exit` and `on_shmem_exit` in ipc.c.
fn wait_for_end(client: *Client) !void {
    for (0..end_reads_max) |_| {
        if (try client.read(CountSenders, .{}) == 0) return;
        try client.wait(end_read_ns);
    }
    return error.SessionGoesOn;
}

fn drop(client: *Client) !void {
    try wait_for_end(client);
    try client.execute(drop_slot);
}

fn lose_snapshot(client: *Client) !void {
    const making = try make_slot(client);
    const snapshot = try Snapshot.wait_for(client, making);
    const process = try client.read(SnapshotProcess, .{});
    var sql: [sql_bytes_max]u8 = undefined;
    const kill = try client.submit_sql(try std.fmt.bufPrint(&sql, "SELECT pg_terminate_backend({d})", .{process}));
    var ended: usize = 0;
    while (ended < 2) : (ended += 1) {
        const event = try client.next();
        const kind = if (event.kind == .rows) (try client.next()).kind else event.kind;
        if (event.handle == kill) continue;
        try testing.expect(kind.failed.cause == .server and kind.failed.outcome == .committed);
    }
    try wait_for_end(client);
    const reads = try client.inner.begin(.{ .isolation = .repeatable_read });
    const taking = try client.inner.submit_dynamic_in(reads, snapshot.sql[0..snapshot.len], &.{}, client_module.options);
    _ = try client.expect_failure(taking, .server, .not_committed);
    client.inner.abandon(reads);
    try drop(client);
}

fn make_twice(client: *Client) !void {
    const making = try make_slot(client);
    _ = try Snapshot.wait_for(client, making);
    try testing.expect(client.inner.cancel(making));
    _ = try client.expect_failure(making, .canceled, .committed);
    const again = try client.expect_failure(try make_slot(client), .server, .not_committed);
    try testing.expectEqual(.duplicate_object, again.server.?.sqlstate);
    try drop(client);
}

/// Makes each change in the table `moved`. All of a transaction goes out before the next one, in one transaction.
const Follower = struct {
    client: *Client,
    handle: trompa.Handle,
    transaction: trompa.Transaction = .none,
    table: ?u32 = null,
    /// The transactions that are in `moved`, and the statements that have not ended.
    commits: usize = 0,
    open: usize = 0,
    described: usize = 0,
    unchanged: usize = 0,
    /// The texts of the last new row.
    last: [sql_bytes_max]u8 = undefined,
    last_len: usize = 0,

    fn apply_until(self: *Follower, commits: usize) !void {
        for (0..events_max) |_| {
            if (self.commits == commits and self.open == 0) return;
            try self.take(&try self.client.next());
        }
        return error.Stuck;
    }

    /// Runs a script at the table that moves.
    fn execute(self: *Follower, sql: []const u8) !void {
        _ = try self.client.inner.submit_script(sql, client_module.options);
        self.open += 1;
    }

    fn take(self: *Follower, event: *const trompa.Event) !void {
        if (event.handle != self.handle) return switch (event.kind) {
            .done => self.open -= 1,
            .failed => |*failure| {
                client_module.print_failure(failure);
                return error.RequestFailed;
            },
            else => error.UnexpectedEvent,
        };
        switch (event.kind) {
            .replicating => self.table = null,
            .change => |change| try self.apply(change),
            else => return error.UnexpectedEvent,
        }
    }

    fn apply(self: *Follower, change: *const trompa.Change) !void {
        switch (change.kind) {
            .begin => self.transaction = try self.client.inner.begin(.{}),
            .commit => |position| {
                _ = try self.client.inner.commit(self.transaction, client_module.options);
                self.open += 1;
                self.commits += 1;
                try self.client.inner.confirm(self.handle, position);
            },
            .table => |*table| {
                self.described += 1;
                self.table = table.id;
                try testing.expectEqualStrings("moving", table.name);
                var described = table.columns();
                for (columns) |column| try testing.expectEqualStrings(column[0], described.next().?.name);
                try testing.expectEqual(null, described.next());
            },
            .truncate => {
                try testing.expect(change.truncated_count() == 1 and change.truncated_id(0) == self.table);
                try self.submit("TRUNCATE moved", &.{});
            },
            .insert, .update, .delete => {
                try testing.expectEqual(self.table, change.table_id());
                try self.apply_row(change);
            },
        }
    }

    fn apply_row(self: *Follower, change: *const trompa.Change) !void {
        var buffer: [sql_bytes_max]u8 = undefined;
        var sql: std.Io.Writer = .fixed(&buffer);
        var values: [columns.len + 1]trompa.Value = undefined;
        var key = if (change.old_values()) |old| old.values else change.new_values().?;
        values[0] = .{ .text = key.next().?.text };
        const after = change.new_values() orelse return self.submit("DELETE FROM moved WHERE id = $1::int8", values[0..1]);
        const count = try self.write_values(&sql, change.kind == .insert, after, values[1..]);
        if (change.kind == .update) try sql.writeAll(" WHERE id = $1::int8") else try sql.writeAll(" WHERE $1::text IS NOT NULL");
        try self.submit(sql.buffered(), values[0 .. 1 + count]);
    }

    /// Writes the statement up to its condition. Returns how many values it has.
    fn write_values(self: *Follower, sql: *std.Io.Writer, is_insert: bool, after: trompa.Change.Values, values: []trompa.Value) !usize {
        var texts: std.Io.Writer = .fixed(&self.last);
        var row = after;
        var count: usize = 0;
        try sql.writeAll(if (is_insert) "INSERT INTO moved SELECT " else "UPDATE moved SET ");
        for (columns) |column| {
            const value: trompa.Value = switch (row.next().?) {
                .null => .null,
                .text => |text| .{ .text = text },
                .unchanged => {
                    self.unchanged += 1;
                    continue;
                },
                .binary => return error.UnexpectedForm,
            };
            values[count] = value;
            count += 1;
            if (count > 1) try sql.writeAll(", ");
            if (!is_insert) try sql.print("{s} = ", .{column[0]});
            try sql.print("${d}::text::{s}", .{ count + 1, column[1] });
            try texts.print("{s}|", .{if (value == .text and value.text.len < 64) value.text else ""});
        }
        self.last_len = texts.end;
        return count;
    }

    fn submit(self: *Follower, sql: []const u8, values: []const trompa.Value) !void {
        _ = try self.client.inner.submit_dynamic_in(self.transaction, sql, values, client_module.options);
        self.open += 1;
    }
};
