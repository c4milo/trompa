//! A client that reads from a replica of its server.
const std = @import("std");
const trompa = @import("trompa");
const client_program = @import("client_program.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const testing = std.testing;

/// They are large, and one test runs at a time.
threadlocal var program: client_program.ClientProgram = undefined;
threadlocal var client: client_program.ReplicaClient = undefined;

/// The end of a request that ended well, on this server.
fn expect_server(server: trompa.ServerRole) !trompa.Done {
    for (0..limits.ticks_max) |_| {
        const event = try program.next(.{&client}, &client);
        switch (event.kind) {
            .rows => |rows| while (try rows.next(fixtures.Select)) |_| {},
            .copy_data => |data| while (data.next()) |_| {},
            .done => |done| {
                try testing.expectEqual(server, done.span.server);
                return done;
            },
            else => return error.WrongEvent,
        }
    }
    return error.Stuck;
}

test "a client reads from a replica, and after its own write" {
    try program.init();
    try program.start_replica();
    try client.init(program.client_options());
    for (0..limits.ticks_max) |_| {
        if (client.status().replicas.idle == 1) break;
        try program.tick(.{&client});
    } else return error.Stuck;

    _ = try client.submit(fixtures.Select, .{}, .{ .server = .replica });
    try testing.expectEqual(null, (try expect_server(.replica)).position);
    _ = try client.submit_copy(fixtures.copy_items, .{ .server = .replica });
    _ = try expect_server(.replica);
    // The replica does not have the write yet, so the primary answers.
    _ = try client.submit(fixtures.Insert, .{ .text = "a" }, .{ .wants_position = true });
    const written = (try expect_server(.primary)).position.?;
    _ = try client.submit(fixtures.Select, .{}, .{ .server = .replica, .after = written });
    _ = try expect_server(.primary);
    try expect_transaction(written, .primary);
    program.applied = @intFromEnum(written);
    _ = try client.submit(fixtures.Select, .{}, .{ .server = .replica, .after = written });
    _ = try expect_server(.replica);
    try expect_transaction(written, .replica);
    try program.deinit(.{&client});
}

/// A transaction that reads after `position` runs on this server.
fn expect_transaction(position: trompa.Position, server: trompa.ServerRole) !void {
    const transaction = try client.begin(.{ .server = .replica, .after = position });
    _ = try client.submit_in(transaction, fixtures.Select, .{}, .{});
    _ = try client.commit(transaction, .{});
    _ = try expect_server(server);
    _ = try expect_server(server);
}
