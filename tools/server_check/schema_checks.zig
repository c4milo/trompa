//! The versions of a schema at a server that runs (docs/design.md §4, "Versions of a schema").
const std = @import("std");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_module = @import("client.zig");
const Check = @import("request_checks.zig").Check;
const Client = client_module.Client;
const SchemaResult = trompa_rotor.SchemaResult;
const testing = std.testing;

pub const checks = [_]Check{
    .{ .name = "two runs at once apply each version once", .run = two_runs },
    .{ .name = "a later run applies what is new, and an older program changes nothing", .run = later_run },
    .{ .name = "a version that fails leaves nothing behind", .run = failed_version },
};

const first_versions = [_][]const u8{
    "CREATE TABLE city (id int8 PRIMARY KEY)",
    "ALTER TABLE city ADD COLUMN name text; INSERT INTO city VALUES (1, 'Leticia')",
    "CREATE INDEX city_name ON city (name)",
};
const City = trompa_rotor.SchemaVersions(&first_versions, .{});
const NewerCity = trompa_rotor.SchemaVersions(&(first_versions ++ [_][]const u8{"INSERT INTO city VALUES (2, 'Mocoa')"}), .{});
const Broken = trompa_rotor.SchemaVersions(&.{ "CREATE TABLE river (id int8)", "CREATE TABLE lake (id int8); SELECT 1 / 0" }, .{ .table = "river_versions" });

const latest: u32 = City.latest;
const runs_count: usize = 2;
const events_max: usize = 100;

fn expect(before: u32, now: u32, result: SchemaResult) !void {
    if (result == .failed) client_module.print_failure(&result.failed.failure);
    try testing.expectEqual(SchemaResult{ .version = .{ .before = before, .now = now } }, result);
}

/// The two runs have a connection each, so both find that there is no table, and both make it.
fn two_runs(client: *Client) !void {
    try expect(0, 0, try City.run(&client.inner, .read, client_module.request_timeout));
    var runs: [runs_count]City = @splat(.{});
    for (&runs, 1..) |*run, token| try run.start(&client.inner, .migrate, .{ .token = token, .timeout = client_module.request_timeout });
    var ended: usize = 0;
    for (0..events_max) |_| {
        const event = try client.next();
        const result = try runs[@intCast(event.token - 1)].take(&client.inner, &event) orelse continue;
        if (result == .failed) client_module.print_failure(&result.failed.failure);
        try testing.expectEqual(latest, result.version.now);
        ended += 1;
        if (ended == runs.len) break;
    } else return error.Stuck;
    try client.execute("SELECT 1 / (count(*) = 1)::int FROM city");
    try client.execute("SELECT 1 / (count(*) = 3)::int FROM schema_versions");
}

fn later_run(client: *Client) !void {
    try expect(latest, latest, try NewerCity.run(&client.inner, .read, client_module.request_timeout));
    try expect(latest, latest + 1, try NewerCity.run(&client.inner, .migrate, client_module.request_timeout));
    try expect(latest + 1, latest + 1, try NewerCity.run(&client.inner, .migrate, client_module.request_timeout));
    try testing.expectEqual(SchemaResult{ .newer = latest + 1 }, try City.run(&client.inner, .migrate, client_module.request_timeout));
}

fn failed_version(client: *Client) !void {
    // The second try finds what the first one left.
    for (0..runs_count) |_| {
        const result = try Broken.run(&client.inner, .migrate, client_module.request_timeout);
        try testing.expectEqual(2, result.failed.version);
        try testing.expectEqual(trompa.Outcome.not_committed, result.failed.failure.outcome);
        try testing.expectEqualStrings("22012", &result.failed.failure.server.?.sqlstate.to_text());
        try client.execute("SELECT 1 / (to_regclass('lake') IS NULL AND to_regclass('river') IS NOT NULL)::int");
    }
}
