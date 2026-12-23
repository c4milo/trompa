//! Which server answers a request for a replica, and where the connections to the replicas go (docs/design.md §9,
//! "Replicas").
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.replicated);
const Config = pool_module.Config;
const Handle = pool_module.Handle;
const Insert = fixtures.Insert;
const Select = fixtures.Select;
const second_ns = pool_bench.second_ns;

/// The primary is the first endpoint, and the others are replicas.
fn replicated() Config {
    var config = fixtures.config;
    config.endpoints = &fixtures.endpoints;
    return config;
}

fn init(bench: *Bench, config: *const Config) !void {
    try bench.init(config);
    for (bench.network.hosts[1..]) |*host| host.options.is_standby = true;
}

fn start(bench: *Bench, config: *const Config) !void {
    try init(bench, config);
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(fixtures.replicated.replica_connections, bench.pool.status().replicas.idle);
}

fn read(bench: *Bench, ns: u64) !Handle {
    return bench.pool.submit(Select, .{}, &.{ .deadline_ns = bench.network.now_ns + ns, .server = .replica }, bench.network.now_ns);
}

/// One read ends well, and this server has it.
fn expect_server(bench: *Bench, server: pool_module.ServerRole) !void {
    const handle = try read(bench, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(server, bench.record.server);
    try testing.expectEqual(server == .primary, bench.record.endpoint == 0);
}

test "each replica has a connection, and a request goes to the server that it names" {
    var bench: Bench = undefined;
    try start(&bench, &replicated());
    for (bench.network.hosts[1..]) |*host| try testing.expectEqual(1, host.connections);
    try expect_server(&bench, .replica);
    const handle = try bench.submit(Select, .{}, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expect(bench.record.server == .primary and bench.record.endpoint == 0);
    // Two reads run at one time, and a third one waits for a replica, not for the primary.
    var slow: [3]Handle = undefined;
    for (&slow) |*one| one.* = try bench.pool.submit(fixtures.SelectSlow, .{}, &.{ .deadline_ns = bench.network.now_ns + second_ns, .server = .replica }, bench.network.now_ns);
    try bench.run_for(0);
    const status = bench.pool.status();
    try testing.expect(status.idle == 1 and status.replicas.busy == 2 and status.queued == 1);
    try bench.run_for(3 * second_ns);
    try testing.expectEqual(3, bench.record.finals_count);
    bench.record.finals_count = 0;
    try bench.finish(0);
}

test "a write on a replica fails, and changes nothing" {
    var bench: Bench = undefined;
    try start(&bench, &replicated());
    const now_ns = bench.network.now_ns;
    const alone = try bench.pool.submit(Insert, .{ .id = 1 }, &.{ .deadline_ns = now_ns + second_ns, .server = .replica }, now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = alone, .cause = .server, .outcome = .not_committed }});
    const copy = try copy_fixtures.submit(&bench.pool, 0, &.{ .deadline_ns = now_ns + second_ns, .server = .replica }, now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = copy, .cause = .server, .outcome = .not_committed }});
    try bench.expect_committed(&.{0});
    // It is no reason to look for another replica, nor for another primary.
    try testing.expectEqual(2, bench.pool.status().replicas.idle);
    try testing.expectEqual(3, bench.sessions_started());
    try bench.finish(0);
}

test "a COPY and a transaction run on a replica" {
    var bench: Bench = undefined;
    try start(&bench, &replicated());
    const now_ns = bench.network.now_ns;
    const copy = try bench.pool.submit_copy(copy_fixtures.copy_out, &.{ .deadline_ns = now_ns + second_ns, .server = .replica }, now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = copy, .outcome = .committed }});
    try testing.expectEqual(.replica, bench.record.server);
    const transaction = try bench.pool.begin(&.{ .deadline_ns = now_ns + second_ns, .server = .replica }, now_ns);
    const inside = try bench.submit_in(transaction, Select, .{}, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = inside, .outcome = .in_transaction }, .{ .handle = end, .outcome = .committed } });
    try testing.expectEqual(.replica, bench.record.server);
    try bench.finish(0);
}

test "the primary answers while no replica works, and a transaction still only reads there" {
    var bench: Bench = undefined;
    try start(&bench, &replicated());
    for (bench.network.hosts[1..]) |*host| host.kind = .down;
    for (1..3) |host| bench.network.crash_host(host);
    try bench.run_for(0);
    try expect_server(&bench, .primary);
    try testing.expectEqual(0, bench.pool.status().replicas.idle);
    const now_ns = bench.network.now_ns;
    const transaction = try bench.pool.begin(&.{ .deadline_ns = now_ns + second_ns, .server = .replica }, now_ns);
    const inside = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    const end = try bench.commit(transaction, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{ .{ .handle = inside, .cause = .server, .outcome = .not_committed }, .{ .handle = end, .cause = .transaction_aborted, .outcome = .not_committed } });
    try bench.expect_committed(&.{0});
    // The primary did not become a standby.
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(1, bench.network.hosts[0].connections);
    try bench.run_for(5 * second_ns);
    try testing.expectEqual(.connect, bench.pool.status().replicas.last_failure.?.cause);
    try testing.expectEqual(null, bench.pool.status().last_failure);
    for (bench.network.hosts[1..]) |*host| host.kind = .up;
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(null, bench.pool.status().replicas.last_failure);
    try expect_server(&bench, .replica);
    try bench.finish(0);
}

test "a request for a replica waits until each endpoint had its try" {
    var bench: Bench = undefined;
    try init(&bench, &replicated());
    for (bench.network.hosts[1..]) |*host| host.kind = .silent;
    const handle = try read(&bench, 10 * second_ns);
    try bench.run_for(fixtures.config.connect_ns - 1);
    try testing.expect(bench.pool.status().idle == 1 and bench.pool.status().queued == 1);
    try bench.run_for(3 * second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(.primary, bench.record.server);
    try bench.finish(0);
}

test "with no replica and no primary, the first of both answers" {
    for ([_]usize{ 0, 1 }) |first| {
        var bench: Bench = undefined;
        try init(&bench, &replicated());
        for (&bench.network.hosts) |*host| host.kind = .down;
        const handle = try read(&bench, 60 * second_ns);
        try bench.run_for(10 * second_ns);
        try testing.expectEqual(1, bench.pool.status().queued);
        bench.network.hosts[first].kind = .up;
        try bench.run_for(3 * second_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
        try testing.expectEqual(@as(pool_module.ServerRole, if (first == 0) .primary else .replica), bench.record.server);
        try bench.finish(0);
    }
}

test "a program can ask that its reads wait for a replica" {
    var config = replicated();
    config.without_replica = .wait;
    var bench: Bench = undefined;
    try init(&bench, &config);
    for (bench.network.hosts[1..]) |*host| host.kind = .down;
    const early = try read(&bench, 5 * second_ns);
    const late = try read(&bench, 20 * second_ns);
    try bench.run_for(10 * second_ns);
    try bench.expect_finals(&.{.{ .handle = early, .cause = .deadline, .outcome = .not_committed }});
    bench.network.hosts[2].kind = .up;
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = late, .outcome = .committed }});
    try testing.expectEqual(2, bench.record.endpoint);
    try bench.finish(0);
}

test "a replica that is gone leaves its connections to the other, and gets one back when one comes to its age" {
    var config = replicated();
    config.connection_age_ns = 100 * second_ns;
    var bench: Bench = undefined;
    try start(&bench, &config);
    bench.network.hosts[1].kind = .down;
    bench.network.crash_host(1);
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(2, bench.pool.status().replicas.idle);
    try testing.expectEqual(2, bench.network.hosts[2].connections);
    bench.network.hosts[1].kind = .up;
    try bench.run_for(10 * second_ns);
    try testing.expectEqual(1, bench.network.hosts[1].connections);
    try bench.run_for(100 * second_ns);
    try testing.expectEqual(2, bench.network.hosts[1].connections);
    try testing.expectEqual(2, bench.pool.status().replicas.idle);
    try bench.finish(0);
}

test "a replica that becomes the primary loses its connection, and the pool finds both servers again" {
    var bench: Bench = undefined;
    try start(&bench, &replicated());
    // The primary comes back as a replica.
    bench.network.hosts[0].kind = .down;
    bench.network.promote(1);
    bench.network.crash_host(0);
    // The server says that it is the primary with the first answer after that.
    for (0..2) |_| _ = try read(&bench, second_ns);
    try bench.run_for(5 * second_ns);
    try testing.expectEqual(2, bench.record.finals_count);
    bench.record.finals_count = 0;
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(2, bench.pool.status().replicas.idle);
    // The replica that is left has both connections.
    try testing.expectEqual(2, bench.network.hosts[2].connections);
    bench.network.hosts[0].kind = .up;
    bench.network.hosts[0].options.is_standby = true;
    const write = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = write, .outcome = .committed }});
    try testing.expect(bench.record.server == .primary and bench.record.endpoint == 1);
    const other = try read(&bench, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = other, .outcome = .committed }});
    try testing.expect(bench.record.server == .replica and bench.record.endpoint == 2);
    try bench.finish(0);
}

test "the endpoint of the primary gets no more connections for replicas" {
    var config = fixtures.config;
    var bench: Bench = undefined;
    try bench.init(&config);
    try bench.run_for(60 * second_ns);
    // One try of each kind can go out at one time, before the pool knows what the server is.
    try testing.expect(bench.network.hosts[0].connections <= 2);
    const status = bench.pool.status();
    try testing.expect(status.idle == 1 and status.replicas.idle == 0 and status.replicas.starting == 0);
    try testing.expect(status.replicas.last_failure == null or status.replicas.last_failure.?.cause == .not_replica);
    const handle = try read(&bench, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(.primary, bench.record.server);
    try bench.finish(0);
}

test "another primary among the endpoints is no replica, and gets its next try later" {
    var bench: Bench = undefined;
    var config = replicated();
    config.endpoints = fixtures.endpoints[0..2];
    try bench.init(&config);
    try bench.run_for(10 * second_ns);
    try testing.expectEqual(.not_replica, bench.pool.status().replicas.last_failure.?.cause);
    try testing.expect(bench.sessions_started() < 40);
    // The log says when the next try comes.
    const entry = for (bench.log.entries[0..bench.log.count]) |*entry| {
        if (entry.endpoint == 1) break entry;
    } else return error.NoEntry;
    try testing.expect(entry.kind.start_failed.cause == .not_replica and entry.kind.start_failed.retry_wait_ns > 0);
    try expect_server(&bench, .primary);
    try bench.finish(0);
}

test "a replica that lost one of its connections still answers on the other" {
    var bench: Bench = undefined;
    var config = replicated();
    config.endpoints = fixtures.endpoints[0..2];
    try start(&bench, &config);
    const lost = for (&bench.network.sessions, bench.network.session_hosts) |*session, host| {
        if (session.is_used and host == 1) break session;
    } else unreachable;
    lost.crash();
    try bench.run_for(0);
    try testing.expectEqual(1, bench.pool.status().replicas.idle);
    try expect_server(&bench, .replica);
    try bench.finish(0);
}

test "a pool with no connection to a replica gives its reads to the primary" {
    var config = replicated();
    var bench: pool_bench.Bench(fixtures.small) = undefined;
    try bench.start(&config);
    const now_ns = bench.network.now_ns;
    const handle = try bench.pool.submit(Select, .{}, &.{ .deadline_ns = now_ns + second_ns, .server = .replica }, now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(.primary, bench.record.server);
    try bench.finish(0);
    config.without_replica = .wait;
    try testing.expectError(error.MissingReplicaConnections, bench.init(&config));
}

test "a pool that takes any server gives it the reads for a replica" {
    var bench: pool_bench.Bench(fixtures.small) = undefined;
    var config = fixtures.config;
    config.require = .any;
    try bench.init(&config);
    bench.network.hosts[0].options.is_standby = true;
    const handle = try bench.pool.submit(Select, .{}, &.{ .deadline_ns = second_ns, .server = .replica }, bench.network.now_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(.replica, bench.record.server);
    try bench.finish(0);
}

test "a replica that does not answer does not hold up the primary" {
    var bench: Bench = undefined;
    try init(&bench, &replicated());
    for (bench.network.hosts[1..]) |*host| host.kind = .mute;
    try bench.run_for(0);
    try testing.expectEqual(1, bench.pool.status().idle);
    // One handshake at a time is for replicas too.
    try testing.expectEqual(1, bench.pool.status().replicas.starting);
    try bench.finish(0);
}
