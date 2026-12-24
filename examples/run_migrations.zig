//! Database migrations. The program holds the SQL of each one, and runs those that the database does not have, before it
//! does anything else. Two copies of the program can start at the same moment.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

/// In their order. The first one is version 1. To change the tables later, add a file at the end, and never change one that
/// a database has.
const Migrations = trompa_rotor.SchemaVersions(&.{
    @embedFile("migrations/1_create_users.sql"),
    @embedFile("migrations/2_add_last_seen.sql"),
}, .{});

/// A real program also has its statements here.
const Client = trompa_rotor.Client(.{ .connections = 1 });

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    settings.config.settings = &.{
        .{ .name = "search_path", .value = "shop, public" },
        // A migration that waits for a table holds up each query that comes after it.
        .{ .name = "lock_timeout", .value = "2s" },
    };
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
    try migrate();
    try client.finish();
}

fn migrate() !void {
    // Each migration has a minute.
    switch (try Migrations.run(&client, .migrate, .fromSeconds(60))) {
        .version => |version| std.debug.print("The database was at version {d}, and is at version {d}.\n", .{ version.before, version.now }),
        // A newer copy of the program has been here.
        .newer => |version| {
            std.debug.print("The database is at version {d}, and this program knows only {d}.\n", .{ version, Migrations.latest });
            return error.ProgramTooOld;
        },
        // The migration changed nothing. Those before it stay.
        .failed => |failed| {
            const reason = if (failed.failure.server) |server| server.message else @tagName(failed.failure.cause);
            std.debug.print("Migration {d} failed: {s}\n", .{ failed.version, reason });
            return error.MigrationFailed;
        },
    }
}
