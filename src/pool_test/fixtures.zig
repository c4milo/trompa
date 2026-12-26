//! What the tests of a pool run: the statements of a program, and what the simulated servers answer.
const std = @import("std");
const limits = @import("limits.zig");
const pool = @import("pool");
const sim = @import("sim");
const value = @import("value");
const copy_fixtures = @import("copy_fixtures.zig");
const replication_fixtures = @import("connection_test").replication_fixtures;
const Answer = sim.Answer;
const Statement = value.Statement;

const int8_id: u32 = 20;
const int4_id: u32 = 23;
pub const second_ns: u64 = 1_000_000_000;
pub const minute_ns: u64 = 60_000_000_000;
const id_columns: []const sim.script.Column = &.{.{ .name = "id", .type_id = int8_id }};

/// The time that a slow statement and the wait for a standby take.
pub const slow_ns: u64 = 60 * second_ns;

/// The statements that write. A test runs each of them once, so the database says whether it committed.
pub const writes_count: usize = 32;
/// The same with each COPY from the client, whose places are behind those of the statements.
pub const changes_count: usize = writes_count + copy_fixtures.copies_count;

/// What the server makes of a write.
pub const Write = enum {
    plain,
    /// It runs for `slow_ns`.
    slow,
    /// Its commit waits for `slow_ns`.
    standby,
    /// It fails.
    twice,
    /// Its commit fails.
    later,
    /// It has other columns than the program declares.
    mismatched,

    pub fn of(index: usize) Write {
        return switch (index % 16) {
            0...7 => .plain,
            8...10 => .slow,
            11...12 => .standby,
            13 => .twice,
            14 => .later,
            else => .mismatched,
        };
    }
};

fn write_sql(comptime index: usize) []const u8 {
    return std.fmt.comptimePrint("INSERT {d}", .{index});
}

pub fn WriteStatement(comptime index: usize) type {
    return Statement(write_sql(index), struct { id: i64 }, struct {});
}

pub const Insert = WriteStatement(0);
pub const InsertNext = WriteStatement(1);
pub const InsertThird = WriteStatement(2);
pub const slow: usize = 8;
pub const InsertSlow = WriteStatement(slow);
pub const standby: usize = 11;
pub const InsertStandby = WriteStatement(standby);
pub const InsertTwice = WriteStatement(13);
pub const InsertLater = WriteStatement(14);
pub const InsertMismatched = WriteStatement(15);

/// It fails, because the server or the transaction only reads.
pub const InsertReadOnly = Statement("INSERT read only", struct {}, struct {});

pub const Select = Statement("SELECT items", struct {}, struct { id: i64 });
pub const SelectSlow = Statement("SELECT slow", struct {}, struct { id: i64 });

/// It says how much of the log the server sees.
pub const SelectPlace = Statement("SELECT place", struct {}, struct { place: i64 });

/// The place of each write is its index.
pub const statements: []const type = list: {
    var found: [writes_count + 4]type = undefined;
    for (found[0..writes_count], 0..) |*S, index| S.* = WriteStatement(index);
    found[writes_count] = Select;
    found[writes_count + 1] = SelectSlow;
    found[writes_count + 2] = InsertReadOnly;
    found[writes_count + 3] = SelectPlace;
    const list = found;
    break :list &list;
};

pub const rows = [_][]const ?[]const u8{
    &.{"\x00\x00\x00\x00\x00\x00\x00\x01"},
    &.{"\x00\x00\x00\x00\x00\x00\x00\x02"},
    &.{"\x00\x00\x00\x00\x00\x00\x00\x03"},
};
pub const rows_count: usize = rows.len;

const no_memory: sim.script.Report = .{ .code = "53200", .message = "out of memory" };
pub const violation: sim.script.Report = .{ .code = "23505", .message = "duplicate key", .constraint = "items_pkey" };

fn write_answer(comptime index: usize) Answer {
    var answer: Answer = .{ .sql = write_sql(index), .parameter_type_ids = &.{int8_id}, .tag = "INSERT 0 1", .writes = true };
    switch (Write.of(index)) {
        .plain => {},
        .slow => answer.delay_ns = slow_ns,
        .standby => answer.standby_ns = slow_ns,
        .twice => answer.failure = .{ .stage = .execute, .report = violation },
        .later => answer.failure = .{ .stage = .commit, .report = violation },
        .mismatched => answer.columns = &.{.{ .name = "id", .type_id = int4_id }},
    }
    return answer;
}

/// What a pool asks a server for its place in the log.
const position_answer: Answer = .{
    .sql = "SELECT (CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_insert_lsn() END - '0/0'::pg_lsn)::int8",
    .columns = &.{.{ .name = "int8", .type_id = int8_id }},
    .gives_position = true,
    .tag = "SELECT 1",
};

/// The same script, but no server tells its place before `slow_ns`, which is longer than a probe can take.
pub const answers_with_slow_position = answers_with_position_after(slow_ns);
/// The same, and the insert of the number 1 needs `late_ns`.
pub const answers_with_late_insert = delayed(answers_with_slow_position, Insert.description.sql, late_ns);
/// The same script, and each server needs `late_ns` to tell its place, which a probe allows.
pub const answers_with_late_position = answers_with_position_after(late_ns);
const late_ns: u64 = second_ns / 4;

/// The same script, but the server refuses the savepoint of a transaction that is inside two others.
pub const answers_without_second_savepoint = answers ++ [_]Answer{refusal("SAVEPOINT trompa_2")};
/// The same, but no way back works.
pub const answers_without_way_back = answers ++ [_]Answer{refusal("ROLLBACK TO SAVEPOINT trompa_1")};
/// The same, but the way back needs some time.
pub const answers_with_late_way_back = answers_with_way_back_after(late_ns);
pub const answers_with_slow_way_back = answers_with_way_back_after(slow_ns);
/// The same, but the server fails once more behind the end of a transaction that is inside `depth - 1` others.
pub fn answers_with_failure_behind(comptime depth: []const u8) []const Answer {
    const failure: sim.script.Failure = .{ .stage = .sync, .report = no_memory };
    return answers ++ [_]Answer{.{ .sql = "RELEASE SAVEPOINT trompa_" ++ depth, .tag = "RELEASE", .failure = failure }};
}

fn answers_with_way_back_after(comptime delay_ns: u64) []const Answer {
    return answers ++ [_]Answer{.{ .sql = "ROLLBACK TO SAVEPOINT trompa_1", .tag = "ROLLBACK", .delay_ns = delay_ns }};
}

fn refusal(comptime sql: []const u8) Answer {
    return .{ .sql = sql, .failure = .{ .stage = .execute, .report = no_memory } };
}

fn answers_with_position_after(comptime delay_ns: u64) []const Answer {
    return delayed(answers, position_answer.sql, delay_ns);
}

fn delayed(comptime script: []const Answer, comptime sql: []const u8, comptime delay_ns: u64) []const Answer {
    comptime {
        @setEvalBranchQuota(script.len * sql.len * 2);
        var found: [script.len]Answer = undefined;
        @memcpy(&found, script);
        for (&found) |*answer| if (std.mem.eql(u8, answer.sql, sql)) {
            answer.delay_ns = delay_ns;
        };
        const list = found;
        return &list;
    }
}

/// The answer to each write has the place of the write, and so has that to each COPY.
pub const answers: []const Answer = list: {
    var found: [writes_count]Answer = undefined;
    for (&found, 0..) |*answer, index| answer.* = write_answer(index);
    const list = found ++ copy_fixtures.answers ++ copy_fixtures.other_answers ++ [_]Answer{
        .{ .sql = "SELECT items", .columns = id_columns, .rows = &rows, .tag = "SELECT 3" },
        .{ .sql = "SELECT slow", .columns = id_columns, .rows = &rows, .tag = "SELECT 3", .delay_ns = slow_ns },
        .{ .sql = "SELECT place", .columns = &.{.{ .name = "place", .type_id = int8_id }}, .gives_position = true, .tag = "SELECT 1" },
        position_answer,
        .{ .sql = "BEGIN ISOLATION LEVEL SERIALIZABLE", .failure = .{ .stage = .execute, .report = .{ .code = "0A000", .message = "cannot use serializable mode in a hot standby" } } },
        .{ .sql = "INSERT read only", .failure = .{ .stage = .execute, .report = .{ .code = "25006", .message = "cannot execute INSERT in a read-only transaction" } } },
        .{ .sql = session_sql, .tag = "NOTIFY", .notifies = .{ .channel = "started" } },
        .{ .sql = quiet_session_sql, .tag = "LOAD" },
        .{ .sql = failing_session_sql, .failure = .{ .stage = .execute, .report = .{ .code = "58P01", .message = "could not access file" } } },
    };
    break :list &list;
};

/// What each session runs at its start. The database counts how often it ran.
pub const session_sql = "NOTIFY started";
pub const failing_session_sql = "LOAD 'nothing'";
pub const quiet_session_sql = "LOAD 'auto_explain'";

pub const endpoints = [_]pool.Endpoint{ .{ .host = .{ .name = "db0" } }, .{ .host = .{ .name = "db1" } }, .{ .host = .{ .name = "db2" } } };

/// The longest token of a test. The output of each pool here is small.
pub const token_bytes: usize = 1024;

/// One connection, so that the order of what waits for it is seen.
pub const small: pool.Options = .{
    .statements = statements,
    .connections = 1,
    .requests = 6,
    .request_bytes = 256,
    .message_bytes = 1024,
    .output_bytes = 8192,
    .token_bytes = token_bytes,
    .handshakes = 1,
};

/// The same, with a place for each transaction inside another one up to the limit, and for their statements.
pub const nested: pool.Options = options: {
    var found = small;
    found.requests = pool.limits.nested_transactions_max + 4;
    break :options found;
};

/// One connection to the primary and two to replicas.
pub const replicated: pool.Options = .{
    .statements = statements,
    .connections = 1,
    .replica_connections = 2,
    .requests = 6,
    .request_bytes = 256,
    .message_bytes = 1024,
    .output_bytes = 8192,
    .token_bytes = token_bytes,
    .handshakes = 1,
};

/// The same with another connection to the primary, so that one can fail while the other works.
pub const two_primaries: pool.Options = options: {
    var options = replicated;
    options.connections = 2;
    break :options options;
};

/// More connections than handshakes, so they take turns.
pub const wide: pool.Options = .{
    .statements = statements,
    .connections = 3,
    .requests = 6,
    .request_bytes = 256,
    .message_bytes = 1024,
    .output_bytes = 8192,
    .token_bytes = token_bytes,
    .handshakes = 1,
};

/// A pool that listens.
pub const listening: pool.Options = .{
    .statements = statements,
    .connections = 1,
    .listener = true,
    .requests = 6,
    .request_bytes = 256,
    .message_bytes = pool.limits.notification_bytes_max,
    .output_bytes = 8192,
    .token_bytes = token_bytes,
    .handshakes = 1,
};

/// A pool that replicates. It listens too, so that each connection which takes no request has its place.
pub const replicating: pool.Options = .{
    .statements = statements,
    .connections = 1,
    .listener = true,
    .replicated = &.{ replication_fixtures.Items, replication_fixtures.Tags },
    .requests = 6,
    .request_bytes = 256,
    .message_bytes = pool.limits.notification_bytes_max,
    .output_bytes = 8192,
    .token_bytes = token_bytes,
    .handshakes = 1,
};

/// The channels of the tests. The second one needs its quotes.
pub const channels = [_][]const u8{ "changes", "Jobs \"new\"", "third" };

/// The payload of each notice of a test is its place among them.
pub const payloads: [limits.test_notices_max][]const u8 = list: {
    var found: [limits.test_notices_max][]const u8 = undefined;
    for (&found, 0..) |*payload, place| payload.* = &.{ '0' + place / 100, '0' + place / 10 % 10, '0' + place % 10 };
    break :list found;
};

pub fn place_of(payload: []const u8) !usize {
    return std.fmt.parseInt(usize, payload, 10);
}

/// Another session notifies the channel of this place.
pub fn notify(database: *sim.Database, channel: usize) void {
    database.notify(channels[channel], payloads[database.notice_count], other_session);
}
pub const other_session: u32 = 99;

/// What the random programs use. It is small, so its queue is often full.
pub const random: pool.Options = .{
    .statements = statements,
    .listener = true,
    .replicated = &.{ replication_fixtures.Items, replication_fixtures.Tags },
    .connections = 3,
    .requests = 12,
    .request_bytes = 256,
    .message_bytes = pool.limits.notification_bytes_max,
    .output_bytes = 8192,
    .token_bytes = token_bytes,
    .handshakes = 2,
};

/// The same with replicas.
pub const random_with_replicas: pool.Options = options: {
    var found = random;
    found.connections = 2;
    found.replica_connections = 2;
    break :options found;
};

/// An age that a random program reaches.
pub const short_age_ns: u64 = 10 * second_ns;

/// A pool with no TLS and no login. Its waits are short, so a test comes to each of them.
pub const config: pool.Config = .{
    .endpoints = endpoints[0..1],
    .user = "app",
    .auth = .trust,
    .tls = .cleartext,
    .connect_ns = second_ns,
    .startup_ns = 2 * second_ns,
    .cancel_wait_ns = second_ns,
    .idle_probe_ns = 5 * second_ns,
    .probe_wait_ns = second_ns,
    .connection_age_ns = 1000 * second_ns,
    .backoff_ns_min = second_ns / 10,
    .backoff_ns_max = second_ns,
    .statement_timeout_ms = 0,
};
