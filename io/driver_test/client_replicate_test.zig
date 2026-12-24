//! A client that gets each change of a table.
const std = @import("std");
const sim = @import("sim");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_program = @import("client_program.zig");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const LogChange = sim.replication_log.LogChange;
const LogTable = sim.replication_log.LogTable;
const testing = std.testing;

const Items = trompa.Replicated("items", struct { id: i64 }, struct { id: i64, name: []const u8 });
const Client = trompa_rotor.Client(.{ .statements = &.{fixtures.Select}, .connections = 1, .requests = constants.client_requests, .replicated = &.{Items} });
const int8: u32 = 20;
const text: u32 = 25;
const token: u64 = 1;
const items: LogTable = .{ .id = 1, .name = "items", .columns = &.{ .{ .name = "id", .type_id = int8, .is_key = true }, .{ .name = "name", .type_id = text } } };
const insert: LogChange = .{ .kind = .insert, .tables = &.{&items}, .new = &.{ .{ .binary = "\x00\x00\x00\x00\x00\x00\x00\x05" }, .{ .binary = "a" } } };

/// They are large, and one test runs at a time.
threadlocal var program: client_program.ClientProgram = undefined;
threadlocal var client: Client = undefined;

fn next(handle: trompa.Handle) !trompa.Event.Kind {
    const event = try program.next(.{&client}, &client);
    try testing.expect(event.handle == handle and event.token == token);
    return event.kind;
}

test "a client gets each change of a table, and again after it lost the server" {
    try program.init();
    const log = &program.server.database.log;
    log.slot = .{ .name = "search", .confirmed = 1 };
    log.publication = "items";
    try client.init(program.client_options());
    const handle = try client.replicate(.{ .slot = "search", .publication = "items", .token = token });
    for (0..2) |_| {
        try testing.expect(try next(handle) == .replicating);
        try testing.expect(client.status().replication.?.is_replicating);
        log.commit(&.{insert});
        try testing.expect((try next(handle)).change.kind == .begin);
        const change = (try next(handle)).change;
        const row = try change.new(Items);
        try testing.expect(change.kind == .insert and row.id == 5);
        try testing.expectEqualStrings("a", row.name);
        const position = (try next(handle)).change.kind.commit;
        try client.confirm(handle, position);
        try wait_for_confirmed(log);
        program.end_sessions();
    }
    try testing.expect(try next(handle) == .replicating);
    try testing.expect(client.cancel(handle));
    try testing.expectEqual(trompa.Cause.canceled, (try next(handle)).failed.cause);
    try testing.expectEqual(null, client.status().replication);
    try program.deinit(.{&client});
}

fn wait_for_confirmed(log: *const sim.replication_log.Log) !void {
    for (0..limits.ticks_max) |_| {
        if (log.slot.?.confirmed == log.end) return;
        try program.tick(.{&client});
    }
    return error.Stuck;
}
