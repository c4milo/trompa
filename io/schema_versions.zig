//! Database migrations: the versions of a program's schema (docs/design.md §4, "Versions of a schema"). The database keeps
//! a table with each version that it has. The program holds the SQL of every version, and applies those that it lacks.
const std = @import("std");
const assert = std.debug.assert;
const trompa = @import("trompa");
const client_module = @import("client.zig");
const limits = @import("limits.zig");

pub const SchemaVersionsOptions = struct {
    /// The table of the versions: lowercase letters, digits and `_`. It is in the first schema of the search path.
    table: []const u8 = "schema_versions",
};

/// Whether a run changes the database.
pub const SchemaGoal = enum { read, migrate };

pub const SchemaResult = union(enum) {
    /// The version that the database had at the start of the run, and the one that it has now. A new database has 0.
    version: struct { before: u32, now: u32 },
    /// The database has this version, which the program does not know. This run changed nothing after it saw that.
    newer: u32,
    /// The database keeps each version before this one. The texts of `failure` are valid as long as the event.
    failed: struct { version: u32, failure: trompa.Failure },
};

pub const SchemaError = trompa.SubmitError || error{
    /// The table holds no number of a version, or it lost one that another run had put there.
    VersionsMalformed,
};

pub const SchemaRunError = SchemaError || client_module.WaitError || error{
    /// The client has a request, whose events the call would take.
    HasRequests,
    /// The pool asks for a password or a token. The program gives it before the call.
    CredentialWanted,
};

/// `versions` holds the SQL of each version, and the first one is version 1. A version that a database has never changes:
/// a change of the schema is a new version at the end.
pub fn SchemaVersions(comptime versions: []const []const u8, comptime options: SchemaVersionsOptions) type {
    comptime check_table(options.table);
    return struct {
        const Self = @This();

        /// For trompa alone.
        internal: State = .{},

        /// The version that the program needs.
        pub const latest: u32 = versions.len;
        const create_sql = create_text(options.table);
        const read_sql = std.fmt.comptimePrint("SELECT max(version)::int8 FROM {s}", .{options.table});
        const scripts = scripts_of(versions, options.table);
        /// The least `PoolOptions.request_bytes` for these versions.
        pub const request_bytes_min: usize = longest(&(scripts ++ [_][]const u8{ create_sql, read_sql }));

        const texts: Texts = .{ .create = create_sql, .read = read_sql, .scripts = &scripts, .key = options.table ++ "_pkey" };

        /// Gives the first request to `client`. The program gives the events with the token of `request` to `take`.
        pub fn start(self: *Self, client: anytype, goal: SchemaGoal, request: client_module.RequestOptions) trompa.SubmitError!void {
            self.internal = .{ .goal = goal, .request = request };
            return submit_read(&self.internal, client, &texts);
        }

        /// Takes an event, and gives the next request to `client`. Null while the run goes on. After a result or an error,
        /// the run has no request.
        pub fn take(self: *Self, client: anytype, event: *const trompa.Event) SchemaError!?SchemaResult {
            return take_event(&self.internal, client, &texts, event);
        }

        /// Runs the client's loop to the end of a run. It is for a program that has nothing else in the loop, and no request
        /// in the client. `timeout` is that of each version.
        pub fn run(client: anytype, goal: SchemaGoal, timeout: std.Io.Duration) SchemaRunError!SchemaResult {
            if (client.internal.pool.has_requests()) return error.HasRequests;
            var self: Self = .{};
            try self.start(client, goal, .{ .timeout = timeout });
            // A run has a request until its result, and each request has a final event.
            while (try client.wait()) |event| {
                if (event.kind == .credential_wanted) return error.CredentialWanted;
                if (try self.take(client, &event)) |result| return result;
            }
            unreachable;
        }
    };
}

/// What a run sends.
const Texts = struct {
    create: []const u8,
    read: []const u8,
    scripts: []const []const u8,
    /// The name of the primary key of the table.
    key: []const u8,
};

const State = struct {
    goal: SchemaGoal = .read,
    request: client_module.RequestOptions = .{},
    handle: trompa.Handle = .none,
    phase: enum { reading, creating, applying } = .reading,
    /// What the read gave. Null for no row, and for a number that is no version.
    found: ?u32 = null,
    before: ?u32 = null,
    /// The version that the database has now.
    version: u32 = 0,
    /// The version that another run applied first. A read must then find it.
    taken: ?u32 = null,
};

fn submit_read(state: *State, client: anytype, texts: *const Texts) trompa.SubmitError!void {
    state.phase = .reading;
    state.found = null;
    state.handle = try client.submit_dynamic(texts.read, &.{}, state.request);
}

fn take_event(state: *State, client: anytype, texts: *const Texts, event: *const trompa.Event) SchemaError!?SchemaResult {
    if (event.handle != state.handle) return null;
    switch (event.kind) {
        .rows => |rows| {
            take_rows(state, rows);
            return null;
        },
        .done => return take_done(state, client, texts),
        .failed => |*failure| return take_failure(state, client, texts, failure),
        // They are events of a COPY, of a channel, of a replication and of no request.
        .copy_writable, .copy_data, .listening, .notification, .replicating, .slot_made, .change, .credential_wanted => unreachable,
    }
}

fn take_rows(state: *State, rows: *trompa.Rows) void {
    while (rows.advance()) {
        // A table with no row has no greatest version.
        const greatest = rows.get(?i64, 0) catch return;
        state.found = std.math.cast(u32, greatest orelse 0);
    }
}

fn take_done(state: *State, client: anytype, texts: *const Texts) SchemaError!?SchemaResult {
    switch (state.phase) {
        .reading => {
            state.version = state.found orelse return error.VersionsMalformed;
            // A version that is gone would be applied again and again.
            if (state.version < state.taken orelse 0) return error.VersionsMalformed;
        },
        .creating => state.version = 0,
        .applying => state.version += 1,
    }
    if (state.before == null) state.before = state.version;
    if (state.version > texts.scripts.len) return .{ .newer = state.version };
    if (state.goal == .read or state.version == texts.scripts.len) return .{ .version = .{ .before = state.before.?, .now = state.version } };
    state.phase = .applying;
    state.handle = try client.submit_script(texts.scripts[state.version], state.request);
    return null;
}

fn take_failure(state: *State, client: anytype, texts: *const Texts, failure: *const trompa.Failure) SchemaError!?SchemaResult {
    const server = failure.server orelse return failed(state, failure);
    switch (state.phase) {
        .reading => {
            if (server.sqlstate != .undefined_table) return failed(state, failure);
            // Another run said that it had made the table.
            if (state.taken != null) return error.VersionsMalformed;
            if (state.goal == .read) return .{ .version = .{ .before = 0, .now = 0 } };
            state.phase = .creating;
            state.handle = try client.submit_script(texts.create, state.request);
        },
        .creating => {
            // Another run can make the table after `IF NOT EXISTS` found none. PostgreSQL then finds the table, finds the type
            // of its rows, or breaks a unique index of the catalog (src/backend/catalog/heap.c, heap_create_with_catalog).
            switch (server.sqlstate) {
                .duplicate_table, .duplicate_object, .unique_violation => {},
                else => return failed(state, failure),
            }
            state.taken = 0;
            try submit_read(state, client, texts);
        },
        .applying => {
            // The key of the table makes the second of two runs wait for the first one, and then fail.
            if (server.sqlstate != .unique_violation or !server.is_constraint(texts.key)) return failed(state, failure);
            state.taken = state.version + 1;
            try submit_read(state, client, texts);
        },
    }
    return null;
}

fn failed(state: *const State, failure: *const trompa.Failure) SchemaResult {
    return .{ .failed = .{ .version = if (state.phase == .applying) state.version + 1 else 0, .failure = failure.* } };
}

/// The name goes into the SQL without quotes, and `_pkey` after it must fit in a name of PostgreSQL.
fn check_table(comptime table: []const u8) void {
    if (table.len == 0 or table.len > limits.schema_table_bytes_max) @compileError("trompa: the table of the versions has a name that is empty or too long");
    for (table, 0..) |byte, index| switch (byte) {
        'a'...'z', '_' => {},
        '0'...'9' => if (index == 0) @compileError("trompa: the table " ++ table ++ " starts with a digit"),
        else => @compileError("trompa: the table " ++ table ++ " has another character than a-z, 0-9 and _"),
    };
}

fn create_text(comptime table: []const u8) []const u8 {
    return std.fmt.comptimePrint("CREATE TABLE IF NOT EXISTS {s} (version int4 CONSTRAINT {s}_pkey PRIMARY KEY, apply_time timestamptz NOT NULL DEFAULT now())", .{ table, table });
}

/// The row of a version goes in before its SQL, so of two runs at once the second one does nothing.
fn scripts_of(comptime versions: []const []const u8, comptime table: []const u8) [versions.len][]const u8 {
    var scripts: [versions.len][]const u8 = undefined;
    for (versions, &scripts, 1..) |sql, *script, version| {
        script.* = std.fmt.comptimePrint("INSERT INTO {s} (version) VALUES ({d});\n", .{ table, version }) ++ sql;
    }
    return scripts;
}

fn longest(texts: []const []const u8) usize {
    var bytes: usize = 0;
    for (texts) |text| bytes = @max(bytes, text.len);
    assert(bytes > 0);
    return bytes;
}
