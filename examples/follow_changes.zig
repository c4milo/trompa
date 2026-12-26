//! A search index that follows a table. The server sends each committed change of the table, in the order of the
//! commits, so the index never asks what is new.
//!
//! The server needs `wal_level = logical`, and a limit in `max_slot_wal_keep_size`. The user needs the right
//! `REPLICATION`. And the database needs this, once:
//!
//!     CREATE TABLE items (id bigint PRIMARY KEY, name text NOT NULL, stock integer NOT NULL);
//!     CREATE PUBLICATION items FOR TABLE items;
//!     SELECT pg_create_logical_replication_slot('search', 'pgoutput');
//!
//! The slot keeps the log of the server until this program has it. When you no longer run the program, drop the slot:
//! `SELECT pg_drop_replication_slot('search')`.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

/// The table, its key, and the columns that the index needs.
const Items = trompa.Replicated("items", struct { id: i64 }, struct { id: i64, name: []const u8, stock: i32 });

const AddItem = trompa.Statement(
    "INSERT INTO items (id, name, stock) VALUES ($1, $2, $3) ON CONFLICT (id) DO UPDATE SET stock = items.stock + excluded.stock",
    struct { id: i64, name: []const u8, stock: i32 },
    struct {},
);

/// `replicated` gives the client one connection more, which gets the changes.
const Client = trompa_rotor.Client(.{ .statements = &.{AddItem}, .connections = 1, .requests = 2, .replicated = &.{Items} });

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
    try follow();
    try client.finish();
}

/// Brings each change to the index. A real program has no end, and this one stops after the change that it made itself.
fn follow() !void {
    var index: Index = .{};
    // A real index gives the position that it saved last as `after`.
    const handle = try client.replicate(.{ .slot = "search", .publication = "items" });
    _ = try client.submit(AddItem, .{ .id = 1, .name = "anvil", .stock = 3 }, .{});
    while (index.saved_count == 0) {
        const event = try client.wait() orelse unreachable;
        switch (event.kind) {
            // It comes at the start and after each reconnect. The server then sends again what the index has not saved.
            .replicating => index.start_again(),
            .change => |change| switch (change.kind) {
                // `.table` comes only to a client with `replicates_any_table`.
                .begin, .table => {},
                .insert => index.put(try change.new(Items)),
                .update => index.replace(try change.key(Items), try change.new(Items)),
                .delete => index.remove(try change.key(Items)),
                .truncate => index.clear(),
                .commit => |position| {
                    index.save(position);
                    // The server can now drop its log up to here.
                    try client.confirm(handle, position);
                },
            },
            .failed => |failure| return report(&failure),
            else => {},
        }
    }
}

/// It prints what a real index does.
const Index = struct {
    saved_count: usize = 0,

    /// Drops the changes that came after the last `save`.
    fn start_again(_: *Index) void {}

    fn put(_: *Index, item: Items.Row) void {
        std.debug.print("put {d}: {s}, {d} in stock\n", .{ item.id, item.name, item.stock });
    }

    /// An update can change the key too.
    fn replace(index: *Index, key: Items.Key, item: Items.Row) void {
        if (key.id != item.id) index.remove(key);
        index.put(item);
    }

    fn remove(_: *Index, key: Items.Key) void {
        std.debug.print("remove {d}\n", .{key.id});
    }

    fn clear(_: *Index) void {
        std.debug.print("remove all\n", .{});
    }

    /// Stores the changes of the transaction together with their position, so that no crash can separate them.
    fn save(index: *Index, _: trompa.Position) void {
        index.saved_count += 1;
        std.debug.print("saved\n", .{});
    }
};

fn report(failure: *const trompa.Failure) error{Failed} {
    std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
    if (failure.server) |server| std.debug.print("{s}\n", .{server.message});
    return error.Failed;
}
