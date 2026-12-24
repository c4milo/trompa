//! The versions of a schema, against a server whose answers a test changes as another run would.
const std = @import("std");
const sim = @import("sim");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_program = @import("client_program.zig");
const limits = @import("limits.zig");
const testing = std.testing;
const SchemaResult = trompa_rotor.SchemaResult;

const Versions = trompa_rotor.SchemaVersions(&.{ "CREATE TABLE one", "CREATE TABLE two" }, .{});

const token: u64 = 6;
const int8_id: u32 = 20;
const insert_one = "INSERT INTO schema_versions (version) VALUES (1)";
const insert_two = "INSERT INTO schema_versions (version) VALUES (2)";

/// The places of the answers. The first statement of a script has the row of the version.
const Place = enum(usize) { read, create, insert_one, insert_two, table_one, table_two };
const no_table: sim.script.Failure = .{ .stage = .parse, .report = .{ .code = "42P01", .message = "no table" } };
const no_right: sim.script.Failure = .{ .stage = .parse, .report = .{ .code = "42501", .message = "no right" } };
const is_there: sim.script.Failure = .{ .stage = .execute, .report = .{ .code = "23505", .message = "is there", .constraint = "schema_versions_pkey" } };
const is_table: sim.script.Failure = .{ .stage = .execute, .report = .{ .code = "42P07", .message = "the table is there" } };
const is_type: sim.script.Failure = .{ .stage = .execute, .report = .{ .code = "42710", .message = "the type is there" } };
const is_in_catalog: sim.script.Failure = .{ .stage = .execute, .report = .{ .code = "23505", .message = "is there", .constraint = "pg_type_typname_nsp_index" } };

threadlocal var program: client_program.ClientProgram = undefined;
threadlocal var client: client_program.Client = undefined;
threadlocal var answers: [@typeInfo(Place).@"enum".fields.len]sim.Answer = undefined;
/// The version that the table holds, as the server sends it. A table with no row gives null.
threadlocal var version_bytes: [@sizeOf(i64)]u8 = undefined;
threadlocal var version_row: [1]?[]const u8 = undefined;
threadlocal var version_rows: [1][]const ?[]const u8 = undefined;

fn answer(place: Place) *sim.Answer {
    return &answers[@intFromEnum(place)];
}

fn set_version(version: ?i64) void {
    std.mem.writeInt(i64, &version_bytes, version orelse 0, .big);
    version_row = .{if (version == null) null else &version_bytes};
    version_rows = .{&version_row};
    answer(.read).failure = null;
}

fn start(version: ?i64) !void {
    const columns: []const sim.script.Column = &.{.{ .name = "int8", .type_id = int8_id }};
    answers = .{
        .{ .sql = "SELECT max(version)::int8 FROM schema_versions", .columns = columns, .rows = &version_rows, .tag = "SELECT 1" },
        .{ .sql = "CREATE TABLE IF NOT EXISTS schema_versions (version int4 CONSTRAINT schema_versions_pkey PRIMARY KEY, apply_time timestamptz NOT NULL DEFAULT now())", .tag = "CREATE TABLE", .writes = true },
        .{ .sql = insert_one, .tag = "INSERT 0 1", .writes = true },
        .{ .sql = insert_two, .tag = "INSERT 0 1", .writes = true },
        .{ .sql = "CREATE TABLE one", .tag = "CREATE TABLE", .writes = true },
        .{ .sql = "CREATE TABLE two", .tag = "CREATE TABLE", .writes = true },
    };
    set_version(version);
    try program.init();
    program.server.options.script = &answers;
    try client.init(program.client_options());
}

/// What another run does when this one gets an answer. `at` counts the final events.
const OtherRun = struct { at: usize = 0, version: ?i64 = null };

fn run(goal: trompa_rotor.SchemaGoal, other: ?OtherRun) !SchemaResult {
    var versions: Versions = .{};
    try versions.start(&client, goal, .{ .token = token });
    var ends: usize = 0;
    for (0..limits.ticks_max) |_| {
        const event = try program.next(.{&client}, &client);
        try testing.expectEqual(token, event.token);
        if (event.kind != .rows) {
            if (other) |change| if (change.at == ends) set_version(change.version);
            ends += 1;
        }
        if (try versions.take(&client, &event)) |result| return result;
    }
    return error.Stuck;
}

fn expect_committed(expected: []const Place) !void {
    for (0..answers.len) |place| {
        const count: u32 = for (expected) |one| {
            if (@intFromEnum(one) == place) break 1;
        } else 0;
        try testing.expectEqual(count, program.server.database.committed[place]);
    }
}

fn expect_version(before: u32, now: u32, result: SchemaResult) !void {
    try testing.expectEqual(SchemaResult{ .version = .{ .before = before, .now = now } }, result);
}

test "a new database gets the table and each version" {
    try start(null);
    answer(.read).failure = no_table;
    try expect_version(0, 0, try run(.read, null));
    try expect_committed(&.{});
    try expect_version(0, 2, try run(.migrate, null));
    try expect_committed(&.{ .create, .insert_one, .insert_two, .table_one, .table_two });
    try program.deinit(.{&client});
}

test "a database gets the versions that it lacks alone" {
    try start(1);
    try expect_version(1, 1, try run(.read, null));
    try expect_version(1, 2, try run(.migrate, null));
    try expect_committed(&.{ .insert_two, .table_two });
    set_version(2);
    try expect_version(2, 2, try run(.migrate, null));
    set_version(3);
    try testing.expectEqual(SchemaResult{ .newer = 3 }, try run(.migrate, null));
    try testing.expectEqual(SchemaResult{ .newer = 3 }, try run(.read, null));
    try expect_committed(&.{ .insert_two, .table_two });
    try program.deinit(.{&client});
}

test "a table with no row is a new database" {
    try start(null);
    try expect_version(0, 2, try run(.migrate, null));
    try program.deinit(.{&client});
}

test "a version that another run applied is passed over" {
    try start(null);
    answer(.insert_one).failure = is_there;
    // The row of a version comes before its SQL, which would fail here.
    answer(.table_one).failure = no_right;
    // The read ends first, and then the script.
    try expect_version(0, 2, try run(.migrate, .{ .at = 1, .version = 1 }));
    try expect_committed(&.{ .insert_two, .table_two });
    // The other run was of a newer program.
    set_version(null);
    try testing.expectEqual(SchemaResult{ .newer = 3 }, try run(.migrate, .{ .at = 1, .version = 3 }));
    // It says that it applied the version, and the table does not have it.
    set_version(null);
    try testing.expectError(error.VersionsMalformed, run(.migrate, null));
    try program.deinit(.{&client});
}

test "a table that another run made at the same time is read again" {
    for ([_]sim.script.Failure{ is_table, is_type, is_in_catalog }) |failure| {
        try start(null);
        answer(.read).failure = no_table;
        answer(.create).failure = failure;
        try expect_version(1, 2, try run(.migrate, .{ .at = 1, .version = 1 }));
        answer(.read).failure = no_table;
        try testing.expectError(error.VersionsMalformed, run(.migrate, null));
        try program.deinit(.{&client});
    }
}

test "a version that fails says which one it was, and those before it stay" {
    try start(null);
    // The program's own SQL breaks a unique constraint of its own.
    answer(.table_two).failure = is_in_catalog;
    const result = try run(.migrate, null);
    try testing.expectEqual(2, result.failed.version);
    try testing.expectEqual(trompa.SqlState.unique_violation, result.failed.failure.server.?.sqlstate);
    try expect_committed(&.{ .insert_one, .table_one });
    answer(.read).failure = no_right;
    try testing.expectEqual(0, (try run(.migrate, null)).failed.version);
    answer(.read).failure = no_table;
    answer(.create).failure = no_right;
    try testing.expectEqual(0, (try run(.migrate, null)).failed.version);
    try program.deinit(.{&client});
}

test "a number that is no version is an error" {
    for ([_]i64{ -1, std.math.maxInt(u32) + 1 }) |version| {
        try start(version);
        try testing.expectError(error.VersionsMalformed, run(.migrate, null));
        answer(.read).rows = &.{};
        try testing.expectError(error.VersionsMalformed, run(.migrate, null));
        try expect_committed(&.{});
        try program.deinit(.{&client});
    }
}

test "a run that would take the events of a request does not start" {
    try start(2);
    _ = try client.submit_dynamic("SELECT max(version)::int8 FROM schema_versions", &.{}, .{});
    try testing.expectError(error.HasRequests, Versions.run(&client, .read, .fromSeconds(1)));
    try testing.expect((try program.next(.{&client}, &client)).kind == .rows);
    try program.expect_done(.{&client}, &client, .committed);
    try program.deinit(.{&client});
}

test "the least size of a request holds the longest text" {
    const Long = trompa_rotor.SchemaVersions(&.{ "a", "b" ** 1000 }, .{ .table = "versions" });
    try testing.expectEqual("INSERT INTO versions (version) VALUES (2);\n".len + 1000, Long.request_bytes_min);
    try testing.expectEqual(2, Long.latest);
}
