//! Types that are not built in: a composite type of the database, the vector of the extension pgvector, and a type that the
//! program reads and writes itself. The program finds the shops near a person that fit best to what that person likes. The
//! database needs this first:
//!
//!     CREATE EXTENSION vector;
//!     CREATE TYPE address AS (street text, number int4);
//!     CREATE TABLE shops (name text, address address, place point, taste vector(3));
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const Address = struct {
    street: []const u8,
    number: ?i32,

    pub const postgres_type = "address";
};

/// A `point` of PostgreSQL has two numbers of 64 bits.
const Place = struct {
    x: f64,
    y: f64,

    pub const postgres_type = "point";

    pub fn from_postgres(bytes: []const u8) trompa.ReadError!Place {
        var reader: trompa.BinaryReader = .init(bytes);
        const place: Place = .{ .x = try reader.float(f64), .y = try reader.float(f64) };
        try reader.finish();
        return place;
    }

    pub fn to_postgres(place: *const Place, writer: *trompa.BinaryWriter) trompa.WriteError!void {
        try writer.float(f64, place.x);
        try writer.float(f64, place.y);
    }
};

const NearestShops = trompa.Statement(
    "SELECT name, address, place FROM shops WHERE place <-> $1 < 2 ORDER BY taste <-> $2 LIMIT 3",
    struct { near: Place, taste: trompa.Vector },
    struct { name: []const u8, address: Address, place: Place },
);

const Client = trompa_rotor.Client(.{ .statements = &.{NearestShops}, .connections = 1, .requests = 4 });

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });

    // How much the person likes sweet, sour and spicy food.
    const taste = [_]f32{ 0.9, 0.1, 0.5 };
    _ = try client.submit(NearestShops, .{ .near = .{ .x = 4, .y = -74 }, .taste = .from(&taste) }, .{ .timeout = .fromSeconds(5) });

    while (try client.wait()) |event| switch (event.kind) {
        .rows => |rows| while (try rows.next(NearestShops)) |row| {
            std.debug.print("{s}, {s} {?d}, at {d} {d}\n", .{ row.name, row.address.street, row.address.number, row.place.x, row.place.y });
        },
        .done => |done| std.debug.print("{d} shops\n", .{done.rows_affected}),
        // `type_mismatch` says that `address` has other attributes in the database.
        .failed => |failure| std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome }),
        // The other events are those of a COPY and of a channel.
        else => unreachable,
    };
    try client.finish();
}
