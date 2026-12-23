//! A load of many rows, and a copy of the table as CSV. A load is the fastest way to fill a table: the client sends the
//! rows one after the other, and waits for no answer between two of them.
//!
//! The table is `CREATE TABLE items (id bigint PRIMARY KEY, name text NOT NULL, stock integer NOT NULL)`.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const Item = struct { id: i64, name: []const u8, stock: i32 };
/// The name of each field is the name of its column.
const LoadItems = trompa.Load("items", Item);

const Client = trompa_rotor.Client(.{ .connections = 1, .requests = 4 });

const items = [_]Item{
    .{ .id = 1, .name = "anvil", .stock = 3 },
    .{ .id = 2, .name = "rope, 10 m", .stock = 40 },
    .{ .id = 3, .name = "bell", .stock = 0 },
};

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
    std.debug.print("{d} items loaded\n", .{try load()});
    try print_csv();
    try client.finish();
}

/// Loads each item, or none of them.
fn load() !u64 {
    var next: usize = 0;
    _ = try client.submit_load(LoadItems, .{ .timeout = .fromSeconds(60) });
    while (try client.wait()) |event| switch (event.kind) {
        // The send buffer has free space. `put` is false when the next row does not fit.
        .copy_writable => |writer| {
            while (next < items.len and try writer.put(LoadItems, items[next])) next += 1;
            if (next == items.len) writer.finish();
        },
        .done => |done| return done.rows_affected,
        .failed => |failure| return report(&failure),
        else => unreachable,
    };
    return error.NoAnswer;
}

fn print_csv() !void {
    _ = try client.submit_copy("COPY items TO STDOUT (FORMAT csv, HEADER)", .{});
    while (try client.wait()) |event| switch (event.kind) {
        // Each line ends with its own line feed.
        .copy_data => |reader| while (reader.next()) |line| std.debug.print("{s}", .{line}),
        .done => return,
        .failed => |failure| return report(&failure),
        else => unreachable,
    };
}

fn report(failure: *const trompa.Failure) error{Failed} {
    std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
    if (failure.server) |*server| std.debug.print("{s}\n", .{server.message});
    return error.Failed;
}
