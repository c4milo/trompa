//! Reads from a primary with two replicas. The replicas fall behind, die and come back, and one of them becomes the
//! primary. The program that runs this one does what each order says.
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const loss_checks = @import("loss_checks.zig");
const statements = @import("statements.zig");
const testing = std.testing;

pub const Client = client_module.ClientOf(.{
    .statements = &.{ statements.InsertItem, statements.HasItem, statements.Session, statements.PauseReplay, statements.ResumeReplay },
    .connections = 1,
    .replica_connections = replicas_count,
    .requests = 4,
});

pub const replicas_count = 2;
/// A connection ends soon, so that the pool spreads those that it has over the replicas that are there.
pub const connection_age_ns: u64 = 2 * std.time.ns_per_s;

/// How long a check waits for the replicas, and for how many tries. A server that starts after a crash takes a while.
const search_ns: u64 = 60 * std.time.ns_per_s;
const tries_max: usize = 10_000;
const pause_ns: u64 = 20 * std.time.ns_per_ms;
const writes_count: usize = 100;

const from_replica: @TypeOf(client_module.options) = .{ .timeout = client_module.request_timeout, .server = .replica };

/// One number for each server, as `statements.Session` gives it.
const Sessions = [replicas_count]i32;

const State = struct {
    client: *Client,
    first: i32,
    second: i32,
    /// The next row to write.
    id: i64 = 1000,
};

pub fn run(client: *Client, primary_port: u16, replica_ports: [replicas_count]u16) !void {
    var state: State = .{ .client = client, .first = -@as(i32, replica_ports[0]), .second = -@as(i32, replica_ports[1]) };
    const both: Sessions = .{ state.first, state.second };
    try find(&state, statements.Session, both);
    try read_own_writes(&state);
    try read_from_late_replicas(&state, both);
    try refuse_writes(&state);
    try read_in_transaction(&state);
    try copy_from_replica(&state);

    try order(&state, "kill first\n");
    try find(&state, statements.Session, @splat(state.second));
    try read_own_writes(&state);
    try order(&state, "kill second\n");
    try find(&state, statements.Session, @splat(primary_port));
    try order(&state, "start both\n");
    try find(&state, statements.Session, both);
    try read_own_writes(&state);

    // The first replica takes the place of the primary, and the second one follows it.
    try order(&state, "switch\n");
    try change_primary(&state, -state.first);
    try find(&state, statements.Session, @splat(state.second));
    try read_own_writes(&state);
}

fn order(state: *State, text: []const u8) !void {
    try loss_checks.give_order(state.client.io, text);
}

/// Reads until both connections to replicas are with these servers, in either order. A request can lose its server on
/// the way.
fn find(state: *State, comptime S: type, expected: Sessions) !void {
    const end_ns = state.client.now_ns() + search_ns;
    var found: ?Sessions = null;
    for (0..tries_max) |_| {
        if (state.client.now_ns() > end_ns) break;
        // They go out together, so each connection gets one.
        var handles: [replicas_count]trompa.Handle = undefined;
        for (&handles) |*handle| handle.* = try state.client.inner.submit(S, .{}, from_replica);
        found = try read_both(state.client, S, &handles);
        if (found) |sessions| if (is_same(sessions, expected)) return;
        try state.client.wait(pause_ns);
    }
    std.debug.print("expected {any}, found {any}\n", .{ expected, found });
    return error.NoSuchReplicas;
}

fn is_same(found: Sessions, expected: Sessions) bool {
    return std.meta.eql(found, expected) or std.meta.eql(found, .{ expected[1], expected[0] });
}

/// Null when one of the requests failed.
fn read_both(client: *Client, comptime S: type, handles: *const [replicas_count]trompa.Handle) !?Sessions {
    var sessions: Sessions = undefined;
    var ended: usize = 0;
    var failed: usize = 0;
    for (0..2 * replicas_count) |_| {
        const event = try client.next();
        const index = std.mem.indexOfScalar(trompa.Handle, handles, event.handle) orelse return error.OtherRequest;
        switch (event.kind) {
            .rows => |rows| while (try rows.next(S)) |row| {
                sessions[index] = row.value;
            },
            .done => ended += 1,
            .failed => failed += 1,
            .copy_writable, .copy_data, .listening, .notification, .credential_wanted, .replicating, .slot_made, .change => return error.UnexpectedEvent,
        }
        if (ended + failed == replicas_count) return if (failed == 0) sessions else null;
    }
    return error.Stuck;
}

/// Writes and reads while another server becomes the primary, until requests find it at this port. A request can fail in
/// that time. But no read that ends well misses the write before it.
fn change_primary(state: *State, port: i32) !void {
    const client = state.client;
    const end_ns = client.now_ns() + search_ns;
    for (0..tries_max) |_| {
        if (client.now_ns() > end_ns) break;
        if (try try_write(state)) |position| {
            var options = from_replica;
            options.after = position;
            const handle = try client.inner.submit(statements.HasItem, .{ .id = state.id }, options);
            if (try loss_checks.value_of(client, statements.HasItem, handle)) |is_there| try testing.expect(is_there);
        }
        const session = try client.submit(statements.Session, .{});
        if (try loss_checks.value_of(client, statements.Session, session) == port) return;
    }
    return error.NoPrimary;
}

/// The position behind one more row, or null when its request failed or lost its server.
fn try_write(state: *State) !?trompa.Position {
    state.id += 1;
    var options = client_module.options;
    options.wants_position = true;
    const handle = try state.client.inner.submit(statements.InsertItem, .{ .id = state.id }, options);
    return switch (try state.client.end_of(handle)) {
        .done => |done| done.position,
        .failed => null,
    };
}

/// Writes one row, and gives the position behind it.
fn write(state: *State) !trompa.Position {
    return try try_write(state) orelse error.NoPosition;
}

/// Whether a server that has the log up to `position` has the last row, and which one that was.
fn read_last(state: *State, position: ?trompa.Position) !client_module.Answer(statements.HasItem) {
    var options = from_replica;
    options.after = position;
    return state.client.read_from(statements.HasItem, .{ .id = state.id }, options);
}

/// No read misses the write before it, and the replicas answer some of them.
fn read_own_writes(state: *State) !void {
    for (0..writes_count) |_| {
        const position = try write(state);
        try testing.expect((try read_last(state, position)).value);
    }
    for (0..tries_max) |_| {
        const position = try write(state);
        try state.client.wait(pause_ns);
        const answer = try read_last(state, position);
        try testing.expect(answer.value);
        if (answer.server == .replica) return;
    }
    return error.NoReplicaHasTheWrite;
}

/// Replicas that apply nothing do not have the write, so the primary answers what must see it.
fn read_from_late_replicas(state: *State, both: Sessions) !void {
    try find(state, statements.PauseReplay, both);
    const position = try write(state);
    try testing.expectEqual(client_module.Answer(statements.HasItem){ .value = true, .server = .primary }, try read_last(state, position));
    try testing.expectEqual(client_module.Answer(statements.HasItem){ .value = false, .server = .replica }, try read_last(state, null));
    try testing.expectEqual(.primary, try read_twice(state, position));
    try find(state, statements.ResumeReplay, both);
}

/// Reads the last row in a transaction, and gives the server that did it.
fn read_twice(state: *State, position: trompa.Position) !trompa.ServerRole {
    const inner = &state.client.inner;
    const transaction = try inner.begin(.{ .timeout = client_module.request_timeout, .server = .replica, .after = position, .isolation = .repeatable_read });
    for (0..2) |_| {
        const handle = try inner.submit_in(transaction, statements.HasItem, .{ .id = state.id }, client_module.options);
        const event = try state.client.next();
        if (event.handle != handle or event.kind != .rows) return error.UnexpectedEvent;
        try testing.expect((try event.kind.rows.next(statements.HasItem)).?.value);
        _ = try state.client.expect_done(handle, .in_transaction);
    }
    const done = try state.client.expect_done(try inner.commit(transaction, client_module.options), .committed);
    return done.span.server.?;
}

fn read_in_transaction(state: *State) !void {
    for (0..tries_max) |_| {
        const position = try write(state);
        try state.client.wait(pause_ns);
        if (try read_twice(state, position) == .replica) return;
    }
    return error.NoReplicaHasTheWrite;
}

/// A replica refuses each write, and it has no serializable transactions.
fn refuse_writes(state: *State) !void {
    const inner = &state.client.inner;
    const alone = try inner.submit(statements.InsertItem, .{ .id = 0 }, from_replica);
    _ = try state.client.expect_server_error(alone, .read_only_sql_transaction);
    const transaction = try inner.begin(.{ .timeout = client_module.request_timeout, .server = .replica, .isolation = .serializable });
    const inside = try inner.submit_in(transaction, statements.Session, .{}, client_module.options);
    _ = try state.client.expect_server_error(inside, .feature_not_supported);
    inner.abandon(transaction);
}

fn copy_from_replica(state: *State) !void {
    const handle = try state.client.inner.submit_copy("COPY (SELECT pg_is_in_recovery()) TO STDOUT", .{ .timeout = client_module.request_timeout, .server = .replica });
    const event = try state.client.next();
    if (event.handle != handle or event.kind != .copy_data) return error.UnexpectedEvent;
    try testing.expectEqualStrings("t\n", event.kind.copy_data.next().?);
    _ = try state.client.expect_done(handle, .committed);
}
