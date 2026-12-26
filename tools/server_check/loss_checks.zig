//! What a request ends with when its server dies, and how the pool finds the next server. The program that runs
//! this one kills and starts the servers: it does so each time that this one writes an order to its output.
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const request_checks = @import("request_checks.zig");
const statements = @import("statements.zig");
const Client = client_module.Client;
const testing = std.testing;

/// How long a pool looks for a server again. A server that starts after a crash takes a while.
const search_ns: u64 = 60 * std.time.ns_per_s;
const tries_max: usize = 1000;

/// Kill the server, and start it again without a standby to wait for.
pub const restart_order = "restart\n";
/// Kill the primary, and make the standby the new one.
const promote_order = "promote\n";

pub fn give_order(io: std.Io, order: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, order);
}

/// Waits until a session of the server waits for what `event` names.
pub fn wait_for_session(client: *Client, event: []const u8) !void {
    for (0..tries_max) |_| {
        if (try client.read(statements.IsWaiting, .{ .event = event })) return;
    }
    return error.NoSessionWaits;
}

/// The server dies in three places. The second connection of the pool sees when the first one is there.
pub fn lose_server(client: *Client) !void {
    // The commit is in the server's log, and it waits for a standby. So it happened, and nobody said so.
    try request_checks.set_standby(client, "nobody");
    const written = try client.submit(statements.InsertItem, .{ .id = 100 });
    try lose(client, written, .{ .event = "SyncRep", .outcome = .unknown, .id = 100, .is_there = true });

    // The commit runs a trigger that sleeps. So it did not happen, and nobody said so.
    const sleeping = try client.submit(statements.SleepAtCommit, .{ .id = 101 });
    try lose(client, sleeping, .{ .event = "PgSleep", .outcome = .unknown, .id = 101, .is_there = false });

    // No commit went out.
    const transaction = try client.inner.begin(.{ .timeout = client_module.request_timeout });
    const inserted = try client.inner.submit_in(transaction, statements.InsertItem, .{ .id = 102 }, client_module.options);
    _ = try client.expect_done(inserted, .in_transaction);
    const last = try client.inner.submit_in(transaction, statements.Sleep, .{ .seconds = 60 }, client_module.options);
    try lose(client, last, .{ .event = "PgSleep", .outcome = .not_committed, .id = 102, .is_there = false });
    const end = try client.inner.commit(transaction, client_module.options);
    try testing.expectEqual(trompa.Outcome.not_committed, (try client.end_of(end)).outcome());
}

const Loss = struct {
    /// What the session waits for when its server dies.
    event: []const u8,
    outcome: trompa.Outcome,
    id: i64,
    /// Whether the database has the row after it started again.
    is_there: bool,
};

fn lose(client: *Client, handle: trompa.Handle, loss: Loss) !void {
    try wait_for_session(client, loss.event);
    try give_order(client.io, restart_order);
    _ = try client.expect_failure(handle, .connection, loss.outcome);
    _ = try find_session(client);
    try testing.expectEqual(loss.is_there, try client.read(statements.HasItem, .{ .id = loss.id }));
}

/// The number of the session that the pool finds: the port of its server, below zero at a standby.
fn find_session(client: *Client) !i32 {
    const end_ns = client.now_ns() + search_ns;
    for (0..tries_max) |_| {
        if (client.now_ns() > end_ns) break;
        const handle = try client.submit(statements.Session, .{});
        if (try value_of(client, statements.Session, handle)) |session| return session;
    }
    return error.NoServer;
}

/// The only value that a request reads, or null when it found no server, or lost it.
pub fn value_of(client: anytype, comptime S: type, handle: trompa.Handle) !?@FieldType(S.Row, "value") {
    var value: ?@FieldType(S.Row, "value") = null;
    for (0..tries_max) |_| {
        const event = try client.next();
        if (event.handle != handle) return error.OtherRequest;
        switch (event.kind) {
            .rows => |rows| while (try rows.next(S)) |row| {
                value = row.value;
            },
            .done => return value,
            .failed => return null,
            .copy_writable, .copy_data, .listening, .notification, .credential_wanted, .replicating, .slot_made, .change => return error.UnexpectedEvent,
        }
    }
    return error.Stuck;
}

/// The first endpoint is a standby, so the pool takes the second one. Then the primary dies, and the standby takes
/// its place.
pub fn change_server(client: *Client, primary_port: u16, standby_port: u16) !void {
    try testing.expectEqual(@as(i32, primary_port), try find_session(client));
    try request_checks.set_standby(client, "*");
    _ = try client.expect_done(try client.submit(statements.InsertItem, .{ .id = 200 }), .committed);
    try give_order(client.io, promote_order);
    // The pool can still have a session with the server that dies.
    for (0..tries_max) |_| {
        if (try find_session(client) == standby_port) break;
    } else return error.OldServer;
    try testing.expect(try client.read(statements.HasItem, .{ .id = 200 }));
}

/// A pool that takes any server reads from a standby.
pub fn read_standby(client: *Client, standby_port: u16) !void {
    try testing.expectEqual(-@as(i32, standby_port), try find_session(client));
    _ = try client.expect_failure(try client.submit(statements.InsertItem, .{ .id = 201 }), .server, .not_committed);
}
