//! One query on a rotor loop, over TLS. The program reads the users of the last day.
const std = @import("std");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const UsersSince = trompa.Statement(
    "SELECT id, email, last_seen FROM users WHERE created_at >= $1 ORDER BY created_at LIMIT 20",
    struct { since: trompa.Timestamp },
    struct { id: trompa.Uuid, email: []const u8, last_seen: ?trompa.Timestamp },
);

const Pool = trompa.Pool(.{ .statements = &.{UsersSince}, .connections = 1, .requests = 4 });
const Driver = trompa_rotor.Driver(Pool, .{});

const seconds_per_day = 86_400;
const query_limit_ns = 5 * std.time.ns_per_s;

var host: common.Host = undefined;
var settings: common.Settings = undefined;
var pool: Pool = undefined;
var driver: Driver = undefined;

pub fn main(init: std.process.Init) !void {
    try host.init(init);
    try settings.read(init);
    try pool.init(&settings.config, host.crypto);
    try driver.init(&pool, &host.loop);

    const now = host.now();
    const since: trompa.Timestamp = try .from_unix_seconds(@intCast(now.unix_seconds - seconds_per_day));
    const options: trompa.RequestOptions = .{ .deadline_ns = now.monotonic_ns + query_limit_ns };
    _ = try pool.submit(UsersSince, .{ .since = since }, &options, now.monotonic_ns);

    var finished = false;
    while (!finished) {
        try host.tick(&driver);
        while (pool.take()) |event| finished = try on_event(event) or finished;
    }
    pool.close(host.now().monotonic_ns);
    while (!pool.closed()) try host.tick(&driver);
}

/// Prints the event, and returns whether it was the query's final event.
fn on_event(event: trompa.Event) !bool {
    switch (event.kind) {
        // `row.email` points into the pool's memory, and is valid until the next `take`.
        .rows => |rows| while (try rows.next(UsersSince)) |row| {
            std.debug.print("{f} {s}\n", .{ row.id, row.email });
        },
        .done => |done| {
            std.debug.print("{d} users\n", .{done.rows_affected});
            return true;
        },
        .failed => |failure| {
            std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
            // A request that found no connection says `deadline`. This says why there was none.
            if (pool.status().last_failure) |connect| std.debug.print("no connection: {t}\n", .{connect.cause});
            return true;
        },
    }
    return false;
}
