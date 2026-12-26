//! Many callers wait on one loop, and each gets its answer when its query ends. The calls stand
//! for the requests of an HTTP server: `on_request` and `on_gone` are what its handlers do. The
//! server uses the same loop, so this program gives each event of the loop to its owner itself.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const ReadUser = trompa.Statement(
    "SELECT email FROM users WHERE id = $1",
    struct { id: trompa.Uuid },
    struct { email: []const u8 },
);

const Client = trompa_rotor.Client(.{ .statements = &.{ReadUser}, .connections = 8, .requests = calls_max });

const calls_max = 64;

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
var client: Client = undefined;

/// The handler. It starts a query and returns, and the loop runs on.
fn on_request(call: *Call, user_id: trompa.Uuid) void {
    call.waits = true;
    call.status = 404;
    call.query = client.submit(ReadUser, .{ .id = user_id }, .{
        .token = call.token(),
        .timeout = .fromSeconds(2),
    }) catch {
        // Every request slot is in use: the caller learns it at once, and nothing queues.
        return respond(call, 503, "");
    };
}

/// The caller went away. The query's final event still arrives, and `Call.of` finds no call.
fn on_gone(call: *Call) void {
    _ = client.cancel(call.query);
    call.end();
}

fn on_event(event: trompa.Event) !void {
    const call = Call.of(event.token) orelse return;
    switch (event.kind) {
        // The row lies in the client's memory until the next `take`, so the response is written here.
        .rows => |rows| if (try rows.next(ReadUser)) |row| {
            call.status = 200;
            write_body(call, row.email);
        },
        .done => respond(call, call.status, ""),
        .failed => respond(call, 503, ""),
        // The other events are those of a COPY and of a channel.
        else => unreachable,
    }
}

fn write_body(_: *Call, body: []const u8) void {
    std.debug.print("{s}\n", .{body});
}

fn respond(call: *Call, status: u16, body: []const u8) void {
    std.debug.print("{d} {s}\n", .{ status, body });
    call.end();
}

var loop: rotor.Loop = undefined;
var events: [64]rotor.Event = undefined;
var settings: common.Settings = undefined;

/// One round of the program's loop.
fn tick() !void {
    // `WaitLimit.least` joins the limits of more parts.
    loop.wait_until(client.drive());
    const count = try loop.tick(&events, rotor.constants.wait_ns_max);
    for (events[0..count]) |event| {
        if (client.apply(event)) continue;
        // The server takes its own events here.
        return error.UnexpectedEvent;
    }
    while (client.take()) |event| try on_event(event);
}

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    // Without `name_servers`, the client reads /etc/resolv.conf. A test gives its own here.
    const name_servers = try read_name_server(init.environ_map);
    try client.init(.{
        .io = init.io,
        .loop = &loop,
        .config = settings.config,
        .name_servers = if (name_servers) |*found| found else &.{},
    });

    for (calls[0..3], 0..) |*call, index| on_request(call, .{ .bytes = @splat(@intCast(index)) });
    on_gone(&calls[2]);
    while (calls[0].waits or calls[1].waits) try tick();

    client.close();
    while (!client.closed()) try tick();
}

/// A name server on this machine, at the port that `NAME_SERVER_PORT` says.
fn read_name_server(environment: *const std.process.Environ.Map) !?[1]trompa_rotor.NameServer {
    const port = try std.fmt.parseInt(u16, environment.get("NAME_SERVER_PORT") orelse return null, 10);
    const loopback: trompa.Address = .{ .family = .ipv4, .bytes = .{ 127, 0, 0, 1 } ++ .{0} ** 12 };
    return .{.{ .address = loopback, .port = port }};
}
