//! What a program gets of a table, and what a slot keeps, against a real server (docs/design.md §4, "Logical replication").
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const follower_module = @import("follower.zig");
const loss_checks = @import("loss_checks.zig");
const Client = follower_module.Client;
const EachType = follower_module.EachType;
const Follower = follower_module.Follower;
const testing = std.testing;

const slot = "search";
const options: trompa.ReplicateOptions = .{ .slot = slot, .publication = "goods" };
const make_slot = "SELECT pg_create_logical_replication_slot('search', 'pgoutput')";
/// Ends the session that has the slot, until no session has it. That of the last check can still be there.
const drop_slot = "DO $$ BEGIN " ++ end_slot ++ " END $$";
/// The same, and the slot is there again before another session can look for it.
const make_slot_again = "DO $$ BEGIN " ++ end_slot ++ " PERFORM pg_create_logical_replication_slot('search', 'pgoutput'); END $$";
const end_slot =
    \\FOR try IN 1..1000 LOOP
    \\  BEGIN
    \\    PERFORM pg_terminate_backend(active_pid) FROM pg_replication_slots WHERE active;
    \\    PERFORM pg_drop_replication_slot('search');
    \\    EXIT;
    \\  EXCEPTION WHEN object_in_use THEN PERFORM pg_sleep(0.001);
    \\  END;
    \\END LOOP;
;
/// Kill the server, and start it again.
const restart_order = "restart\n";
/// Write 32 MB of log in another database, and then make a checkpoint.
const busy_order = "busy\n";
/// Start another program that uses the slot, and end it.
const hold_order = "hold\n";
const release_order = "release\n";
/// `max_slot_wal_keep_size` is 48 MB, which tools/check_servers.py sets for each server.
const kept_bytes_max: i64 = 48 << 20;
const busy_bytes: i64 = 32 << 20;
/// How long a check looks again, and how often.
const polls_max: usize = 400;
const poll_ns: u64 = 100 * std.time.ns_per_ms;
/// The rows of one long transaction.
const rows_count = 20_000;

/// The checks have one replication after another, on the same slot.
pub fn run(client: *Client) !void {
    try client.execute_script(follower_module.tables);
    const checks = .{
        .{ "a slot needs a limit of the log", limit_of_log },
        .{ "a program gets each kind of change", kinds },
        .{ "a program gets each type", types },
        .{ "a long value that did not change", long_values },
        .{ "a table gets a column and loses one", new_columns },
        .{ "a long transaction", long_transaction },
        .{ "what the program cannot follow ends the replication", refusals },
        .{ "a program goes on after its last position", goes_on },
        .{ "one session has the slot at a time", two_sessions },
        .{ "a slot that is made again", new_slot },
        .{ "a program misses no change of a server that dies", lost_server },
        .{ "a slot whose tables are quiet keeps no log of a busy database", quiet_slot },
        .{ "a slot whose program confirms nothing is lost at the limit", late_slot },
    };
    inline for (checks) |check| {
        try client.execute(make_slot);
        check[1](client) catch |err| {
            std.debug.print("{s}: {t}\n", .{ check[0], err });
            return err;
        };
        try client.execute(drop_slot);
    }
}

fn start(follower: *Follower, client: *Client) !void {
    try follower.start(client, options);
    try follower.expect_starts(1);
}

fn limit_of_log(client: *Client) !void {
    var follower: Follower = undefined;
    try client.execute("ALTER SYSTEM SET max_slot_wal_keep_size = -1");
    try reload(client);
    try follower.start(client, options);
    try follower.expect_end(.unlimited_log);
    var accepting = options;
    accepting.accept_unlimited_log = true;
    try follower.start(client, accepting);
    try follower.expect_starts(1);
    try follower.stop();
    try client.execute("ALTER SYSTEM RESET max_slot_wal_keep_size");
    try reload(client);
}

fn reload(client: *Client) !void {
    try client.execute("SELECT 1 FROM pg_reload_conf()");
    // Each session reads the file again when it next has nothing to do.
    try client.wait(200 * std.time.ns_per_ms);
}

fn kinds(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'lamp'), (2, NULL)", "insert goods 1 = 1 lamp; insert goods 2 = 2 null; ");
    try follower.expect("UPDATE shop.goods SET name = 'desk' WHERE id = 1", "update goods 1 = 1 desk; ");
    try follower.expect("UPDATE shop.goods SET id = 3 WHERE id = 1", "update goods 1 = 3 desk; ");
    try follower.expect("DELETE FROM shop.goods WHERE id = 3", "delete goods 3; ");
    try follower.expect("INSERT INTO notes VALUES (1, 'one'); INSERT INTO shop.goods VALUES (4, 'x')", "insert notes 1 = 1 one; insert goods 4 = 4 x; ");
    try follower.expect("TRUNCATE shop.goods, notes", "truncate goods notes; ");
    // What rolled back never comes, not even a part of a transaction.
    try follower.execute("BEGIN; INSERT INTO shop.goods VALUES (5, 'never'); ROLLBACK");
    try follower.expect("BEGIN; INSERT INTO shop.goods VALUES (6, 'a'); SAVEPOINT s; INSERT INTO shop.goods VALUES (7, 'never'); ROLLBACK TO s; INSERT INTO shop.goods VALUES (8, 'b'); COMMIT", "insert goods 6 = 6 a; insert goods 8 = 8 b; ");
    try follower.expect("INSERT INTO whole VALUES (1, 'one')", "insert whole 1 = 1 one; ");
    try follower.expect("UPDATE whole SET body = 'two'", "update whole 1 = 1 two, was 1 one; ");
    try follower.expect("DELETE FROM whole", "delete whole 1, was 1 two; ");
    try follower.expect("TRUNCATE shop.goods", "truncate goods; ");
    try follower.stop();
}

const each_type_sql = "INSERT INTO each_type VALUES (3, true, -4, 5, 0.5, -0.25, -1.99, 'text', '\\x00ff', '30313233-3435-3637-3839-616263646566', " ++
    "'1970-01-01', '00:00:00.000001', '1970-01-01', '1970-01-01 00:00:00+00', '2 days', '192.168.1.5', '[1]', '[2]', 'ok', '{1,NULL}', '{x,NULL}')";

fn types(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    follower.each_type = expect_each_type;
    try follower.expect(each_type_sql, "");
    follower.each_type = expect_nulls;
    try follower.expect("INSERT INTO each_type (id) VALUES (4)", "");
    try testing.expectEqual(2, follower.changes);
    try follower.stop();
}

fn expect_nulls(row: *const EachType.Row) !void {
    try testing.expectEqual(4, row.id);
    inline for (@typeInfo(EachType.Row).@"struct".fields) |field| {
        if (@typeInfo(field.type) == .optional) try testing.expect(@field(row, field.name) == null);
    }
}

fn expect_each_type(row: *const EachType.Row) !void {
    try testing.expect(row.id == 3 and row.@"a bool".? and row.n4.? == -4 and row.o.? == 5 and row.f4.? == 0.5 and row.f8.? == -0.25);
    try testing.expectEqualDeep(trompa.Numeric{ .coefficient = -199, .scale = 2 }, row.n.?);
    try testing.expectEqualStrings("text", row.t.?);
    try testing.expectEqualStrings("\x00\xff", row.b.?.bytes);
    try testing.expectEqualStrings("0123456789abcdef", &row.u.?.bytes);
    try testing.expect(row.d.?.unix_days == 0 and row.c.?.microseconds == 1 and row.ts.?.microseconds == 0 and row.tz.?.unix_microseconds == 0);
    try testing.expectEqual(trompa.Interval{ .days = 2 }, row.i.?);
    try testing.expectEqualStrings(&.{ 192, 168, 1, 5 }, row.a.?.address.bytes[0..4]);
    try testing.expectEqualStrings("[1]", row.j.?.text);
    try testing.expectEqualStrings("[2]", row.jb.?.text);
    try testing.expect(row.m.? == .ok);
    var numbers = row.ns.?.iterator();
    try testing.expectEqual(1, numbers.next().?);
    try testing.expectEqual(null, numbers.next().?);
    var texts = row.ts2.?.iterator();
    try testing.expectEqualStrings("x", texts.next().?.?);
    try testing.expectEqual(null, texts.next().?);
}

fn long_values(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    try store_apart(&follower);
    try follower.expect("INSERT INTO notes VALUES (1, repeat('n', 10000))", "insert notes 1 = 1 10000 bytes; ");
    try follower.expect("UPDATE notes SET id = 2", "update notes 1 = 2 unchanged; ");
    try follower.expect("UPDATE notes SET body = 'short'", "update notes 2 = 2 short; ");
    try follower.expect("INSERT INTO whole VALUES (1, repeat('w', 10000))", "insert whole 1 = 1 10000 bytes; ");
    // The row before the change has the value.
    try follower.expect("UPDATE whole SET id = 2", "update whole 1 = 2 10000 bytes, was 1 10000 bytes; ");
    try follower.expect("TRUNCATE notes, whole", "truncate notes whole; ");
    try follower.stop();
}

/// PostgreSQL compresses a long text of one letter, unless the column forbids it.
fn store_apart(follower: *Follower) !void {
    try follower.execute("ALTER TABLE notes ALTER body SET STORAGE EXTERNAL");
    try follower.execute("ALTER TABLE whole ALTER body SET STORAGE EXTERNAL");
}

fn new_columns(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'one')", "insert goods 1 = 1 one; ");
    try follower.expect("ALTER TABLE shop.goods ADD price int8 NOT NULL DEFAULT 5; INSERT INTO shop.goods VALUES (2, 'two', 2)", "insert goods 2 = 2 two; ");
    try follower.expect("ALTER TABLE shop.goods DROP price; INSERT INTO shop.goods VALUES (3, 'three')", "insert goods 3 = 3 three; ");
    // The program reads `name`, and it is gone now.
    try follower.execute("ALTER TABLE shop.goods RENAME name TO title; INSERT INTO shop.goods VALUES (4, 'four')");
    try follower.expect_end(.type_mismatch);
    try client.execute_script("ALTER TABLE shop.goods RENAME title TO name; DELETE FROM shop.goods");
}

fn long_transaction(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    try follower.execute("INSERT INTO notes SELECT id, 'row ' || id FROM generate_series(1, 20000) id");
    try follower.expect_commits(1);
    try testing.expectEqual(rows_count, follower.changes);
    try follower.expect("TRUNCATE notes", "truncate notes; ");
    try follower.stop();
}

fn refusals(client: *Client) !void {
    var follower: Follower = undefined;
    const wrong = [_]struct { options: trompa.ReplicateOptions, cause: trompa.Cause }{
        // The server says itself that it has no such slot.
        .{ .options = .{ .slot = "nobody", .publication = "goods" }, .cause = .server },
        .{ .options = .{ .slot = slot, .publication = "nothing" }, .cause = .no_publication },
    };
    for (wrong) |case| {
        try follower.start(client, case.options);
        try follower.expect_end(case.cause);
    }
    // The changes of a part come under its own name.
    try follower.start(client, .{ .slot = slot, .publication = "parts" });
    try follower.expect_starts(1);
    try follower.execute("INSERT INTO parts VALUES (1)");
    try follower.expect_end(.unlisted_table);
    // The slot is older than this publication, and it has a change from before.
    try client.execute_script("CREATE PUBLICATION late FOR TABLE shop.goods");
    try follower.start(client, .{ .slot = slot, .publication = "late" });
    try follower.expect_end(.no_publication);
    try client.execute("DROP PUBLICATION late");
}

/// The program stores more than it confirms. It then passes over what it has, and it misses nothing.
fn goes_on(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    follower.confirms = false;
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'one')", "insert goods 1 = 1 one; ");
    try follower.expect("INSERT INTO shop.goods VALUES (2, 'two')", "insert goods 2 = 2 two; ");
    const stored = follower.stored;
    try follower.stop();
    try client.execute("INSERT INTO shop.goods VALUES (3, 'three')");
    var again = options;
    again.after = stored;
    try follower.start(client, again);
    try follower.expect_commits(1);
    try testing.expectEqualStrings("insert goods 3 = 3 three; ", follower.text[0..follower.text_len]);
    try testing.expectEqual(0, follower.repeats);
    try follower.expect("TRUNCATE shop.goods", "truncate goods; ");
    try follower.stop();
}

/// Another session has the slot first, and the client asks again until it is free.
fn two_sessions(client: *Client) !void {
    try loss_checks.give_order(client.io, hold_order);
    try poll(client, is_held);
    var follower: Follower = undefined;
    try follower.start(client, options);
    try poll(client, is_refused);
    try testing.expect(!client.inner.status().replication.?.is_replicating);
    try loss_checks.give_order(client.io, release_order);
    try follower.expect_starts(1);
    try testing.expectEqual(null, client.inner.status().replication.?.last_failure);
    try follower.stop();
}

/// Looks again and again until the answer is yes. The replication has no event in that time.
fn poll(client: *Client, is_so: *const fn (client: *Client) anyerror!bool) !void {
    for (0..polls_max) |_| {
        if (try is_so(client)) return;
        try client.wait(poll_ns);
    }
    return error.Stuck;
}

fn is_held(client: *Client) !bool {
    return client.read(follower_module.IsHeld, .{});
}

fn is_refused(client: *Client) !bool {
    const failure = client.inner.status().replication.?.last_failure orelse return false;
    return failure.server.?.sqlstate == .object_in_use;
}

/// A slot of the same name lacks what came between.
fn new_slot(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'one')", "insert goods 1 = 1 one; ");
    try follower.execute(make_slot_again);
    try follower.expect_end(.slot_lost);
    try client.execute("TRUNCATE shop.goods");
}

/// The server dies between two commits, and while it sends a long transaction. The last commits have no confirmation.
fn lost_server(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'one')", "insert goods 1 = 1 one; ");
    follower.confirms = false;
    try follower.expect("INSERT INTO shop.goods VALUES (2, 'two')", "insert goods 2 = 2 two; ");
    try loss_checks.give_order(client.io, restart_order);
    try follower.expect_starts(2);
    follower.confirms = true;
    try follower.expect("INSERT INTO shop.goods VALUES (3, 'three')", "insert goods 3 = 3 three; ");
    try testing.expect(follower.repeats >= 1);
    follower.changes = 0;
    try follower.execute("INSERT INTO notes SELECT id, 'row ' || id FROM generate_series(1, 20000) id");
    try loss_checks.give_order(client.io, restart_order);
    try follower.expect_starts(3);
    try follower.expect_commits(4);
    try testing.expect(follower.changes >= rows_count);
    try follower.expect("TRUNCATE shop.goods, notes", "truncate goods notes; ");
    try follower.stop();
}

/// The other database writes more than the server keeps for a slot. So the slot is lost when the client tells the server no
/// place.
fn quiet_slot(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    for (0..2) |_| {
        const begin = try client.read(follower_module.LogEnd, .{});
        try loss_checks.give_order(client.io, busy_order);
        try poll_place(client, follower_module.LogEnd, begin + busy_bytes);
        try poll_place(client, follower_module.Confirmed, try client.read(follower_module.LogEnd, .{}));
    }
    try client.execute("CHECKPOINT");
    try poll_place(client, follower_module.Confirmed, try client.read(follower_module.LogEnd, .{}));
    try testing.expect(try client.read(follower_module.Kept, .{}) < busy_bytes);
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'one')", "insert goods 1 = 1 one; ");
    try follower.expect("TRUNCATE shop.goods", "truncate goods; ");
    try follower.stop();
}

fn poll_place(client: *Client, comptime S: type, least: i64) !void {
    for (0..polls_max) |_| {
        if (try client.read(S, .{}) >= least) return;
        try client.wait(poll_ns);
    }
    return error.Stuck;
}

fn late_slot(client: *Client) !void {
    var follower: Follower = undefined;
    try start(&follower, client);
    follower.confirms = false;
    try follower.expect("INSERT INTO shop.goods VALUES (1, 'one')", "insert goods 1 = 1 one; ");
    try loss_checks.give_order(client.io, busy_order);
    try poll(client, is_late);
    try testing.expect(client.inner.status().replication.?.kept_bytes >= busy_bytes);
    try loss_checks.give_order(client.io, busy_order);
    try follower.expect_end(.slot_lost);
    try client.execute("TRUNCATE shop.goods");
}

/// Whether the log says that the slot comes close to its limit.
fn is_late(client: *Client) !bool {
    while (client.inner.take_log()) |entry| if (entry.kind == .replication_late) {
        try testing.expectEqual(kept_bytes_max, @as(i64, @intCast(entry.kind.replication_late.limit_bytes)));
        return true;
    };
    return false;
}
