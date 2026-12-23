//! One query on a rotor loop, over TLS. The program reads the users of the last day.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const UsersSince = trompa.Statement(
    "SELECT id, email, last_seen FROM users WHERE created_at >= $1 ORDER BY created_at LIMIT 20",
    struct { since: trompa.Timestamp },
    struct { id: trompa.Uuid, email: []const u8, last_seen: ?trompa.Timestamp },
);

const Client = trompa_rotor.Client(.{ .statements = &.{UsersSince}, .connections = 1, .requests = 4 });

const seconds_per_day = 86_400;

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });

    const now_seconds = std.Io.Clock.real.now(init.io).toSeconds();
    const since: trompa.Timestamp = try .from_unix_seconds(now_seconds - seconds_per_day);
    _ = try client.submit(UsersSince, .{ .since = since }, .{ .timeout = .fromSeconds(5) });

    while (try client.wait()) |event| switch (event.kind) {
        // `row.email` points into the client's memory, and is valid until the next `wait`.
        .rows => |rows| while (try rows.next(UsersSince)) |row| {
            std.debug.print("{f} {s}\n", .{ row.id, row.email });
        },
        .done => |done| std.debug.print("{d} users\n", .{done.rows_affected}),
        .failed => |failure| {
            std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
            // A request that found no connection says `deadline`. This says why there was none.
            if (client.status().last_failure) |connect| std.debug.print("no connection: {t}\n", .{connect.cause});
        },
        // The other events are those of a COPY and of a channel.
        else => unreachable,
    };
    try client.finish();
}
