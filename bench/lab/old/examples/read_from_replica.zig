//! A read from a replica that sees the program's own write. A replica gets each change some time after the primary, so a
//! read there can miss what the program has just written. This program writes on the primary, and then reads from a
//! replica that has the write.
//!
//! `DATABASE_URL` names the primary and its replicas, such as `postgres://app:secret@db-1.example.com,db-2.example.com/shop`.
//! They can come in any order, because the client asks each server what it is.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const Rename = trompa.Statement(
    "UPDATE users SET name = $2 WHERE id = $1",
    struct { id: trompa.Uuid, name: []const u8 },
    struct {},
);
const ReadName = trompa.Statement(
    "SELECT name FROM users WHERE id = $1",
    struct { id: trompa.Uuid },
    struct { name: []const u8 },
);
const Client = trompa_rotor.Client(.{
    .statements = &.{ Rename, ReadName },
    .connections = 2,
    .replica_connections = 2,
    .requests = 4,
});

const user_id = "00000000-0000-0000-0000-000000000001";

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
    const id: trompa.Uuid = try .parse(user_id);

    // The primary writes, and tells the position of the write in its log.
    const rename = try client.submit(Rename, .{ .id = id, .name = "Ada" }, .{ .wants_position = true });
    while (try client.wait()) |event| switch (event.kind) {
        .done => |done| if (event.handle == rename) {
            // The replica answers when it has the log up to that position. If not, the primary answers.
            const server: trompa.ServerRole = if (done.position == null) .primary else .replica;
            _ = try client.submit(ReadName, .{ .id = id }, .{ .server = server, .after = done.position });
        },
        .rows => |rows| while (try rows.next(ReadName)) |row| std.debug.print("{s}\n", .{row.name}),
        .failed => |failure| std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome }),
        // The other events are those of a COPY and of a channel.
        else => unreachable,
    };
    try client.finish();
}
