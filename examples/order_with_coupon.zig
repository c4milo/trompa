//! A transaction inside another one. It orders something with a coupon, and each coupon works once. When someone used the
//! coupon before, the order goes on without it.
//!
//! The tables are `CREATE TABLE orders (id uuid PRIMARY KEY, total integer NOT NULL)` and
//! `CREATE TABLE used_coupons (code text PRIMARY KEY, order_id uuid NOT NULL)`.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const AddOrder = trompa.Statement(
    "INSERT INTO orders (id, total) VALUES ($1, $2)",
    struct { id: trompa.Uuid, total: i32 },
    struct {},
);
/// It fails with `unique_violation` when the table has the code.
const UseCoupon = trompa.Statement(
    "INSERT INTO used_coupons (code, order_id) VALUES ($1, $2)",
    struct { code: []const u8, order_id: trompa.Uuid },
    struct {},
);
const ReducePrice = trompa.Statement(
    "UPDATE orders SET total = total - 10 WHERE id = $1",
    struct { id: trompa.Uuid },
    struct {},
);

const Client = trompa_rotor.Client(.{ .statements = &.{ AddOrder, UseCoupon, ReducePrice }, .connections = 1, .requests = 8 });

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
    const has_discount = try order(.{ .bytes = @splat(7) }, "WELCOME");
    std.debug.print("ordered, {s}\n", .{if (has_discount) "10 less" else "at the full price"});
    try client.finish();
}

/// Returns whether the coupon worked. No call here waits, so all of it goes to the server at once, or nearly.
fn order(id: trompa.Uuid, code: []const u8) !bool {
    const outer = try client.begin(.{});
    errdefer client.abandon(outer);
    _ = try client.submit_in(outer, AddOrder, .{ .id = id, .total = 80 }, .{});

    // The coupon and the lower price happen together, or neither of them does.
    const inner = try client.begin_in(outer);
    _ = try client.submit_in(inner, UseCoupon, .{ .code = code, .order_id = id }, .{});
    _ = try client.submit_in(inner, ReducePrice, .{ .id = id }, .{});
    const inner_end = try client.commit(inner, .{});

    const outer_end = try client.commit(outer, .{});
    return read_events(inner_end, outer_end);
}

fn read_events(inner_end: trompa.Handle, outer_end: trompa.Handle) !bool {
    var has_discount = false;
    while (try client.wait()) |event| {
        // Each statement has an event too. The first one that fails has the message of the server.
        if (event.kind == .failed) report(&event.kind.failed);
        const is_done = event.kind == .done;
        if (event.handle == inner_end) has_discount = is_done;
        if (event.handle == outer_end) return if (is_done) has_discount else error.NotOrdered;
    }
    return error.NoAnswer;
}

fn report(failure: *const trompa.Failure) void {
    if (failure.server) |server| std.debug.print("{s}\n", .{server.message});
}
