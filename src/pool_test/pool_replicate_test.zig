//! A replication of a pool, and the limits that keep its slot from filling a disk (docs/design.md §4, "Logical
//! replication").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const log_check = @import("log_check.zig");
const pool_bench = @import("pool_bench.zig");
const replication_fixtures = @import("connection_test").replication_fixtures;
const Bench = pool_bench.Bench(fixtures.replicating);
const Copy = replication_fixtures.Copy;
const Handle = pool_module.Handle;
const Tag = @typeInfo(pool_module.LogEntry.Kind).@"union".tag_type.?;
const second_ns = pool_bench.second_ns;
const status_ns = pool_module.constants.replication_status_ns;

const options: pool_module.ReplicateOptions = .{ .slot = "search", .publication = "items" };
const transactions = replication_fixtures.transactions;
/// The place of the connection that replicates, behind the one that listens.
const replicator: usize = fixtures.replicating.connections + 1;
const megabyte: u64 = @import("connection").constants.megabyte;

fn init(bench: *Bench, config: *const pool_module.Config) !void {
    try bench.init(config);
    bench.network.database.log.slot = .{ .name = options.slot, .confirmed = 1 };
    bench.network.database.log.publication = options.publication;
}

fn commit(bench: *Bench, count: usize) void {
    const log = &bench.network.database.log;
    for (0..count) |_| log.commit(transactions[log.transaction_count]);
}

fn replicate(bench: *Bench) !Handle {
    return bench.pool.replicate(&options, bench.network.now_ns);
}

/// A replication whose program has the first `count` transactions.
fn start(bench: *Bench, config: *const pool_module.Config, count: usize) !Handle {
    try init(bench, config);
    commit(bench, count);
    const handle = try replicate(bench);
    try bench.run_for(0);
    try testing.expectEqual(1, bench.record.replicating_count);
    try expect_stored(bench, count);
    return handle;
}

/// The program has these, and the server knows what the program has confirmed.
fn expect_stored(bench: *Bench, count: usize) !void {
    try testing.expectEqual(count, bench.record.program.stored_count);
    try testing.expectEqualDeep(Copy.after(count).*, bench.record.program.stored);
    const status = bench.pool.status().replication.?;
    try testing.expect(status.is_replicating);
    try testing.expectEqual(confirmed(bench), @intFromEnum(status.confirmed));
}

fn confirmed(bench: *const Bench) u64 {
    return bench.network.database.log.slot.?.confirmed;
}

fn log_end(bench: *const Bench) u64 {
    return bench.network.database.log.end;
}

/// The last entry of the log about the connection that replicates.
fn expect_last_entry(bench: *const Bench, tag: Tag) !*const pool_module.LogEntry {
    var last: ?*const pool_module.LogEntry = null;
    for (bench.log.entries[0..bench.log.count]) |*entry| if (entry.connection == replicator) {
        last = entry;
    };
    try testing.expectEqual(tag, std.meta.activeTag(last.?.kind));
    return last.?;
}

test "a program gets each change, and its server learns it" {
    var bench: Bench = undefined;
    _ = try start(&bench, &fixtures.config, 2);
    try testing.expectEqual(log_end(&bench), confirmed(&bench));
    for (2..transactions.len) |count| {
        commit(&bench, 1);
        try bench.run_for(0);
        try expect_stored(&bench, count + 1);
        try testing.expectEqual(log_end(&bench), confirmed(&bench));
    }
    try testing.expect(bench.record.program.repeated == 0 and bench.record.replicating_count == 1);
    try bench.finish(0);
    try testing.expectEqual(null, bench.network.database.log.slot.?.owner);
}

test "the connection opens with `replicate`, and the other requests go on" {
    var bench: Bench = undefined;
    try init(&bench, &fixtures.config);
    try bench.run_for(0);
    try testing.expectEqual(2, bench.sessions_started());
    try testing.expectEqual(null, bench.pool.status().replication);
    _ = try replicate(&bench);
    try testing.expect(!bench.pool.status().replication.?.is_replicating);
    const write = try bench.submit(fixtures.Insert, .{ .id = 1 }, second_ns);
    commit(&bench, 1);
    try bench.run_for(0);
    try testing.expectEqual(3, bench.sessions_started());
    try bench.expect_finals(&.{.{ .handle = write, .outcome = .committed }});
    try expect_stored(&bench, 1);
    try testing.expect(bench.pool.status().idle == 1 and bench.pool.status().busy == 0);
    // It has no age, and no probe of a request.
    try bench.run_for(2 * fixtures.config.connection_age_ns);
    try testing.expectEqual(1, bench.record.replicating_count);
    try bench.finish(0);
}

test "a slot whose tables are quiet keeps no log of the others" {
    var bench: Bench = undefined;
    _ = try start(&bench, &fixtures.config, 1);
    for (0..5) |_| {
        bench.network.database.log.grow(megabyte);
        // The program gets no event, so only the time makes the pool say it.
        try bench.run_for(status_ns);
        try testing.expectEqual(log_end(&bench), confirmed(&bench));
        try testing.expectEqual(0, bench.pool.status().replication.?.kept_bytes);
    }
    try testing.expectEqual(1, bench.record.program.stored_count);
    try bench.finish(0);
}

test "a slot keeps what the program has not confirmed, and the log says once that it is late" {
    var bench: Bench = undefined;
    try init(&bench, &fixtures.config);
    bench.record.confirms = false;
    const handle = try replicate(&bench);
    commit(&bench, 1);
    const limit_bytes: u64 = @intCast(bench.network.database.log.limit_megabytes * @as(i64, @intCast(megabyte)));
    // Less than half of the limit, then more, and then still more.
    for ([_]u64{ limit_bytes / 2 - megabyte, 2 * megabyte, megabyte }, [_]usize{ 0, 1, 0 }) |bytes, entries| {
        bench.network.database.log.grow(bytes);
        bench.log.count = 0;
        try bench.run_for(2 * status_ns);
        try testing.expectEqual(1, confirmed(&bench));
        const status = bench.pool.status().replication.?;
        try testing.expectEqual(limit_bytes, status.limit_bytes);
        try testing.expectEqual(log_end(&bench) - 1, status.kept_bytes);
        var late_count: usize = 0;
        for (bench.log.entries[0..bench.log.count]) |*entry| late_count += @intFromBool(entry.kind == .replication_late);
        try testing.expectEqual(entries, late_count);
    }
    bench.log.count = 0;
    try bench.pool.confirm(handle, bench.record.program.position.?);
    // The server has not received it.
    try testing.expectEqual(1, @intFromEnum(bench.pool.status().replication.?.confirmed));
    try bench.run_for(status_ns);
    try testing.expectEqual(log_end(&bench), confirmed(&bench));
    // It says so again after it was in time.
    commit(&bench, 1);
    bench.network.database.log.grow(limit_bytes);
    try bench.run_for(2 * status_ns);
    const late = (try expect_last_entry(&bench, .replication_late)).kind.replication_late;
    try testing.expect(late.limit_bytes == limit_bytes and late.kept_bytes >= limit_bytes and bench.log.count == 1);
    // And so it does for another replication.
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(0);
    _ = try replicate(&bench);
    try bench.run_for(2 * status_ns);
    _ = try expect_last_entry(&bench, .replication_late);
    try bench.finish(0);
}

test "each word to the server has the time" {
    const now_us = (@as(i64, sim.certificates.valid_at) - pool_module.constants.unix_seconds_of_2000) * pool_module.constants.microseconds_per_second;
    for ([_]enum { status, confirm, cancel }{ .status, .confirm, .cancel }) |word| {
        errdefer std.debug.print("{t}\n", .{word});
        var bench: Bench = undefined;
        try init(&bench, &fixtures.config);
        bench.record.confirms = word == .confirm;
        if (word == .confirm) commit(&bench, 1);
        const handle = try replicate(&bench);
        try bench.run_for(if (word == .status) status_ns else 0);
        if (word == .cancel) try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
        try bench.run_for(0);
        try testing.expectEqual(now_us, bench.network.database.log.slot.?.status_at_us);
        try bench.finish(0);
    }
}

test "a lost session loses no change" {
    var bench: Bench = undefined;
    _ = try start(&bench, &fixtures.config, 1);
    bench.record.confirms = false;
    commit(&bench, 2);
    try bench.run_for(0);
    try testing.expectEqual(3, bench.record.program.stored_count);
    bench.network.crash();
    commit(&bench, 1);
    try bench.run_for(second_ns);
    try testing.expectEqual(2, bench.record.replicating_count);
    // The program had confirmed one alone, so two came again.
    try testing.expectEqual(2, bench.record.program.repeated);
    try expect_stored(&bench, 4);
    try testing.expectEqual(null, bench.pool.status().replication.?.last_failure);
    try bench.finish(0);
}

test "a replication follows the primary to another server" {
    var config = fixtures.config;
    config.endpoints = fixtures.endpoints[0..2];
    var bench: Bench = undefined;
    _ = try start(&bench, &config, 2);
    bench.network.hosts[1].options.is_standby = true;
    bench.network.hosts[0].kind = .down;
    bench.network.crash_host(0);
    try bench.run_for(5 * second_ns);
    const failure = bench.pool.status().replication.?.last_failure.?;
    try testing.expect(failure.cause == .not_primary or failure.cause == .connect);
    bench.network.promote(1);
    const log = &bench.network.database.log;
    log.fail_over(log.end, confirmed(&bench));
    commit(&bench, 1);
    try bench.run_for(5 * second_ns);
    try expect_stored(&bench, 3);
    try testing.expectEqual(2, bench.record.replicating_count);
    try bench.finish(0);
}

test "a replication starts at the server that the other requests have" {
    var config = fixtures.config;
    config.endpoints = fixtures.endpoints[0..2];
    var bench: Bench = undefined;
    try init(&bench, &config);
    bench.network.hosts[0].options.is_standby = true;
    try bench.run_for(second_ns);
    const attempts = bench.network.hosts[0].attempts;
    _ = try replicate(&bench);
    try bench.run_for(second_ns);
    try testing.expect(bench.pool.status().replication.?.is_replicating);
    try testing.expectEqual(attempts, bench.network.hosts[0].attempts);
    try bench.finish(0);
}

/// The replication ends for `cause`, and the pool opens no other session for it.
fn expect_refused(bench: *Bench, handle: Handle, cause: core.Cause, code: ?core.SqlState) !void {
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = cause, .outcome = .not_committed }});
    try testing.expectEqual(code, bench.record.failure_code);
    try testing.expectEqual(null, bench.pool.status().replication);
    const sessions = bench.sessions_started();
    try bench.run_for(second_ns);
    try testing.expectEqual(sessions, bench.sessions_started());
}

const Log = sim.replication_log.Log;

/// What changes at the server, and how the replication then ends.
const Refusal = struct {
    change: *const fn (log: *Log) void,
    cause: core.Cause,
    code: ?core.SqlState = null,
    fn take_right(log: *Log) void {
        log.may_replicate = false;
    }

    fn take_slot(log: *Log) void {
        log.slot = null;
    }

    fn take_publication(log: *Log) void {
        log.publication = null;
    }

    fn take_limit(log: *Log) void {
        log.limit_megabytes = -1;
    }

    fn lose_slot(log: *Log) void {
        log.slot.?.is_lost = true;
    }
};

const refusals = [_]Refusal{
    .{ .change = Refusal.take_right, .cause = .server, .code = .insufficient_privilege },
    .{ .change = Refusal.take_slot, .cause = .server, .code = .undefined_object },
    .{ .change = Refusal.take_publication, .cause = .no_publication },
    .{ .change = Refusal.take_limit, .cause = .unlimited_log },
    .{ .change = Refusal.lose_slot, .cause = .slot_lost },
};

test "a replication ends when its server cannot serve it, and says why" {
    // With an `inline for`, each case would have a bench of its own on the stack. Five are more than a Mac gives.
    for (refusals, 0..) |refusal, index| {
        errdefer std.debug.print("refusal {d}\n", .{index});
        var bench: Bench = undefined;
        try init(&bench, &fixtures.config);
        refusal.change(&bench.network.database.log);
        try expect_refused(&bench, try replicate(&bench), refusal.cause, refusal.code);
        const failed = (try expect_last_entry(&bench, .start_failed)).kind.start_failed;
        try testing.expectEqual(@as(pool_module.ConnectCause, if (refusal.code == null) .replication else .server), failed.cause);
        try bench.finish(0);
    }
}

test "a table that the program does not list ends the replication, which names it" {
    const other: sim.replication_log.LogTable = .{ .id = 16_500, .schema = "shop", .name = "orders", .columns = replication_fixtures.items.columns };
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config, 1);
    bench.network.database.log.commit(&.{.{ .kind = .insert, .tables = &.{&other}, .new = &.{ .null, .null, .null, .null } }});
    try expect_refused(&bench, handle, .unlisted_table, null);
    try testing.expectEqualStrings("shop.orders", bench.record.table[0..bench.record.table_len]);
    try testing.expectEqual(.unusable, (try expect_last_entry(&bench, .ended)).kind.ended.cause);
    try bench.finish(0);
}

test "a pool replicates again after the program has the final event" {
    var bench: Bench = undefined;
    const first = try start(&bench, &fixtures.config, 1);
    try testing.expectError(error.AlreadyReplicating, replicate(&bench));
    commit(&bench, 1);
    try testing.expect(bench.pool.cancel(first, bench.network.now_ns));
    try testing.expect(!bench.pool.cancel(first, bench.network.now_ns));
    try testing.expectEqual(null, bench.pool.status().replication);
    try testing.expectError(error.AlreadyReplicating, replicate(&bench));
    try testing.expectEqual(first, bench.pool.take().?.handle);
    // The last session has not ended, and the next one waits for that.
    var again = options;
    again.after = bench.record.program.position;
    const second = try bench.pool.replicate(&again, bench.network.now_ns);
    try testing.expect(second != first);
    try bench.pool.confirm(first, bench.record.program.position.?);
    try bench.run_for(second_ns);
    try expect_stored(&bench, 2);
    try testing.expectEqual(0, bench.record.program.repeated);
    try testing.expectEqual(2, bench.record.replicating_count);
    try bench.finish(0);
    try bench.expect_finals(&.{.{ .handle = second, .cause = .closed, .outcome = .not_committed }});
}

test "the server receives the last position when the program ends the replication" {
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config, 1);
    bench.record.confirms = false;
    commit(&bench, 1);
    try bench.run_for(0);
    const position = bench.record.program.position.?;
    try testing.expect(confirmed(&bench) < @intFromEnum(position));
    try bench.pool.confirm(handle, position);
    try testing.expect(bench.pool.cancel(handle, bench.network.now_ns));
    try bench.run_for(0);
    try testing.expectEqual(@intFromEnum(position), confirmed(&bench));
    try testing.expectEqual(null, bench.network.database.log.slot.?.owner);
    try testing.expectEqual(.closed, (try expect_last_entry(&bench, .ended)).kind.ended.cause);
    try bench.finish(0);
}

test "a program ends the replication while it holds a change, or before it has one" {
    var bench: Bench = undefined;
    try init(&bench, &fixtures.config);
    commit(&bench, 1);
    const early = try replicate(&bench);
    try testing.expect(bench.pool.cancel(early, bench.network.now_ns));
    try bench.run_for(0);
    try testing.expectEqual(0, bench.record.replicating_count);
    const held = try replicate(&bench);
    try bench.run_untaken(0);
    try testing.expect(bench.pool.take().?.kind == .replicating);
    const change = bench.pool.take().?;
    // A second one is refused, and the program still has the change.
    try testing.expectError(error.AlreadyReplicating, replicate(&bench));
    try bench.run_untaken(0);
    try testing.expect(change.kind == .change and bench.pool.more(held));
    try testing.expect(bench.pool.cancel(held, bench.network.now_ns));
    try testing.expect(change.kind.change.kind.begin.transaction_id == 1);
    try testing.expectEqual(.canceled, bench.pool.take().?.kind.failed.cause);
    try testing.expectEqual(null, bench.pool.take());
    // The program has not taken the event of the next one.
    const untaken = try replicate(&bench);
    try bench.run_untaken(second_ns);
    try testing.expect(bench.pool.cancel(untaken, bench.network.now_ns));
    try testing.expectEqual(.canceled, bench.pool.take().?.kind.failed.cause);
    try bench.finish(0);
}

test "a server that says nothing for too long is lost, and one with a slow program is not" {
    var bench: Bench = undefined;
    _ = try start(&bench, &fixtures.config, 1);
    // The program holds an event for longer than that.
    commit(&bench, 1);
    try bench.run_untaken(0);
    const held = bench.pool.take().?.kind.change;
    const stream = &bench.network.sessions[bench.network.sockets[replicator].session.?].server.stream;
    const statuses = stream.statuses;
    const rounds = 2 * fixtures.config.replication_timeout_ns / status_ns;
    for (0..rounds) |_| try bench.run_untaken(status_ns);
    try testing.expectEqual(rounds, stream.statuses - statuses);
    try testing.expectEqual(null, try bench.record.program.take(held));
    try bench.run_for(0);
    try testing.expectEqual(1, bench.record.replicating_count);
    try expect_stored(&bench, 2);
    bench.network.sockets[replicator].is_silent = true;
    commit(&bench, 1);
    try bench.run_for(fixtures.config.replication_timeout_ns - status_ns);
    try testing.expectEqual(1, bench.record.replicating_count);
    bench.log.count = 0;
    try bench.run_for(3 * status_ns);
    try testing.expectEqual(2, bench.record.replicating_count);
    try testing.expectEqual(.no_answer, bench.log.entries[0].kind.ended.cause);
    try expect_stored(&bench, 3);
    try bench.finish(0);
}

test "a slot that another session has is asked for again, with a longer wait each time" {
    var bench: Bench = undefined;
    try init(&bench, &fixtures.config);
    bench.network.database.log.slot.?.owner = 99;
    const first = try replicate(&bench);
    try bench.run_for(20 * second_ns);
    const status = bench.pool.status().replication.?;
    try testing.expect(!status.is_replicating and status.last_failure.?.cause == .server);
    try testing.expectEqual(.object_in_use, status.last_failure.?.server.?.sqlstate);
    // The longest wait is a second, so there are few tries.
    try testing.expect(bench.sessions_started() < 100);
    // Another replication does not wait because of the last one.
    try testing.expect(bench.pool.cancel(first, bench.network.now_ns));
    try bench.run_for(0);
    _ = try replicate(&bench);
    try testing.expectEqual(0, bench.pool.internal.state.replicator.reconnect.failures);
    bench.network.database.log.slot.?.owner = null;
    commit(&bench, 1);
    try bench.run_for(2 * second_ns);
    try expect_stored(&bench, 1);
    try bench.finish(0);
}

test "a server that starts no changes in time gets another try" {
    var bench: Bench = undefined;
    try init(&bench, &fixtures.config);
    bench.network.hosts[0].kind = .mute;
    _ = try replicate(&bench);
    try bench.run_for(fixtures.config.startup_ns - 1);
    try testing.expect(!bench.pool.status().replication.?.is_replicating);
    try bench.run_for(1);
    try testing.expectEqual(.timeout, bench.pool.status().replication.?.last_failure.?.cause);
    bench.network.hosts[0].kind = .up;
    commit(&bench, 1);
    try bench.run_for(5 * second_ns);
    try expect_stored(&bench, 1);
    try bench.finish(0);
}

test "a program confirms only a commit that came" {
    var bench: Bench = undefined;
    const handle = try start(&bench, &fixtures.config, 1);
    const last = @intFromEnum(bench.record.program.position.?);
    try testing.expectError(error.UnknownPosition, bench.pool.confirm(handle, @enumFromInt(last + 1)));
    const channel = try bench.pool.listen("changes", &.{}, bench.network.now_ns);
    try testing.expectError(error.UnknownPosition, bench.pool.confirm(channel, @enumFromInt(last)));
    try bench.pool.confirm(handle, @enumFromInt(last));
    try bench.finish(0);
}

test "each wrong name is refused, and so is a pool with no slot for a request" {
    var bench: Bench = undefined;
    try init(&bench, &fixtures.config);
    try testing.expectError(error.InvalidSlot, bench.pool.replicate(&.{ .slot = "Search", .publication = "items" }, 0));
    try testing.expectError(error.InvalidPublication, bench.pool.replicate(&.{ .slot = "search", .publication = "" }, 0));
    for (0..fixtures.replicating.requests) |_| _ = try bench.submit(fixtures.Select, .{}, second_ns);
    try testing.expectError(error.QueueFull, replicate(&bench));
    try bench.finish(0);
    try testing.expectError(error.Closed, replicate(&bench));
}

test "a replication waits for a credential, as each other connection does" {
    var bench: Bench = undefined;
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = null, .iterations_min = 1 } };
    try init(&bench, &config);
    bench.network.hosts[0].options.login = .{ .password = "secret" };
    _ = try replicate(&bench);
    try bench.run_for(second_ns);
    try testing.expect(bench.record.asks == 1 and bench.record.replicating_count == 0);
    try bench.pool.set_password("secret");
    commit(&bench, 1);
    try bench.run_for(second_ns);
    try expect_stored(&bench, 1);
    try bench.finish(0);
}

test "a password that the server does not take yet ends no replication" {
    var bench: Bench = undefined;
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = "secret", .iterations_min = 1 } };
    try init(&bench, &config);
    bench.network.hosts[0].options.login = .{ .password = "older" };
    _ = try replicate(&bench);
    try bench.run_for(second_ns);
    try testing.expectEqual(.invalid_password, bench.pool.status().replication.?.last_failure.?.server.?.sqlstate);
    bench.network.hosts[0].options.login = .{ .password = "secret" };
    commit(&bench, 1);
    try bench.run_for(3 * second_ns);
    try expect_stored(&bench, 1);
    try bench.finish(0);
}
