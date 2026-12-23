//! Many callers wait on one loop, and each gets its answer when its query ends. The calls stand
//! for the requests of an HTTP server: `on_request` and `on_gone` are what its handlers do. The
//! server's name is resolved by cocuyo.
const std = @import("std");
const cocuyo = @import("cocuyo");
const dns = @import("cocuyo_rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const ReadUser = trompa.Statement(
    "SELECT email FROM users WHERE id = $1",
    struct { id: trompa.Uuid },
    struct { email: []const u8 },
);

const Pool = trompa.Pool(.{ .statements = &.{ReadUser}, .connections = 8, .requests = calls_max });
const Resolver = dns.Resolver(.{ .lookups = 2 * Pool.sockets_max });
const Driver = trompa_rotor.Driver(Pool, .{ .Resolver = Resolver });

const calls_max = 64;
const call_limit_ns = 2 * std.time.ns_per_s;

/// A call that waits. Its token is its index and its generation, so an event that comes after the
/// call ended finds no call.
const Call = struct {
    generation: u32 = 0,
    waits: bool = false,
    query: trompa.Handle = .none,
    status: u16 = 0,

    fn token(call: *const Call) u64 {
        const index: u64 = (@intFromPtr(call) - @intFromPtr(&calls)) / @sizeOf(Call);
        return index << 32 | call.generation;
    }

    fn of(token_value: u64) ?*Call {
        const call = &calls[@intCast(token_value >> 32)];
        const generation: u32 = @truncate(token_value);
        return if (call.waits and call.generation == generation) call else null;
    }

    fn end(call: *Call) void {
        call.waits = false;
        call.generation +%= 1;
    }
};

var calls: [calls_max]Call = @splat(.{});
var pool: Pool = undefined;

/// The handler. It starts a query and returns, and the loop runs on.
fn on_request(call: *Call, user_id: trompa.Uuid, now_ns: u64) void {
    call.waits = true;
    call.status = 404;
    const options: trompa.RequestOptions = .{
        .token = call.token(),
        .deadline_ns = now_ns + call_limit_ns,
    };
    call.query = pool.submit(ReadUser, .{ .id = user_id }, &options, now_ns) catch {
        // Every request slot is in use: the caller hears so at once, and nothing queues.
        return respond(call, 503, "");
    };
}

/// The caller went away. The query's final event still arrives, and `Call.of` finds no call.
fn on_gone(call: *Call, now_ns: u64) void {
    _ = pool.cancel(call.query, now_ns);
    call.end();
}

fn on_event(event: trompa.Event) !void {
    const call = Call.of(event.token) orelse return;
    switch (event.kind) {
        // The row lies in the pool's memory until the next `take`, so the response is written here.
        .rows => |rows| if (try rows.next(ReadUser)) |row| {
            call.status = 200;
            write_body(call, row.email);
        },
        .done => respond(call, call.status, ""),
        .failed => respond(call, 503, ""),
    }
}

/// The program's loop calls this after each tick.
pub fn deliver_all() !void {
    while (pool.take()) |event| try on_event(event);
}

fn write_body(_: *Call, body: []const u8) void {
    std.debug.print("{s}\n", .{body});
}

fn respond(call: *Call, status: u16, body: []const u8) void {
    std.debug.print("{d} {s}\n", .{ status, body });
    call.end();
}

var host: common.Host = undefined;
var settings: common.Settings = undefined;
var resolver: Resolver = undefined;
var driver: Driver = undefined;

pub fn main(init: std.process.Init) !void {
    try host.init(init);
    try settings.read(init);
    // A program reads its name servers from /etc/resolv.conf, with `cocuyo.resolv_conf`.
    const environment = init.environ_map;
    const address = cocuyo.Address.parse(environment.get("NAME_SERVER") orelse "127.0.0.53") orelse return error.BadAddress;
    const port = try std.fmt.parseInt(u16, environment.get("NAME_SERVER_PORT") orelse "53", 10);
    const servers = [_]cocuyo.Server{.{ .endpoint = .{ .address = address, .port = port } }};
    const names: cocuyo.Config = .{ .servers = &servers, .search = &.{} };
    const seed = host.crypto.random.int(u64);
    try resolver.init(&host.loop, &names, null, seed, host.now().monotonic_ns);

    try pool.init(&settings.config, host.crypto);
    driver.init_with_resolver(&pool, &host.loop, &resolver);

    for (calls[0..3], 0..) |*call, index| {
        on_request(call, .{ .bytes = @splat(@intCast(index)) }, host.now().monotonic_ns);
    }
    on_gone(&calls[2], host.now().monotonic_ns);
    while (calls[0].waits or calls[1].waits) {
        try host.tick(&driver);
        try deliver_all();
    }
    pool.close(host.now().monotonic_ns);
    while (!pool.closed()) try host.tick(&driver);
}
