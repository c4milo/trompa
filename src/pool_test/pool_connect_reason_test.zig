//! What a request says that found no connection until its deadline (docs/design.md §8).
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Bench = pool_bench.Bench(fixtures.small);
const NoConnection = pool_bench.NoConnection;
const ReplicatedBench = pool_bench.Bench(fixtures.replicated);
const TwoPrimaryBench = pool_bench.Bench(fixtures.two_primaries);
const WideBench = pool_bench.Bench(fixtures.wide);
const Insert = fixtures.Insert;
const second_ns = pool_bench.second_ns;

/// The requests that ended since the last call, in this order. Each failed for this cause, and found no connection for that
/// reason, or says nothing of one.
fn expect_reasons(bench: anytype, causes: []const core.Cause, reasons: []const ?NoConnection) !void {
    const record = &bench.record;
    try testing.expectEqual(causes.len, record.finals_count);
    for (causes, record.finals[0..causes.len]) |cause, *final| try testing.expectEqual(cause, final.cause);
    for (reasons, record.no_connection[0..reasons.len]) |*expected, *found| try testing.expectEqual(expected.*, found.*);
    record.finals_count = 0;
}

test "a request that found no connection says why the last one did not start" {
    var config = fixtures.config;
    config.settings = &.{.{ .name = "search_path", .value = "shop" }};
    const reason: NoConnection = .{ .cause = .server, .code = .undefined_object };
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.refused_setting = "search_path";
    _ = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(second_ns);
    try expect_reasons(&bench, &.{.deadline}, &.{reason});
    // The statement and the end of a transaction wait for the same connection.
    const early = try bench.begin(second_ns);
    _ = try bench.submit_in(early, Insert, .{ .id = 2 }, 5 * second_ns);
    _ = try bench.commit(early, second_ns);
    try bench.run_for(second_ns);
    try expect_reasons(&bench, &.{ .deadline, .deadline }, &.{ reason, reason });
    // The program can go on with a transaction whose deadline has passed.
    const late = try bench.begin(second_ns);
    const inner = try bench.begin_in(late);
    _ = try bench.submit_in(inner, Insert, .{ .id = 3 }, 5 * second_ns);
    try bench.run_for(second_ns);
    _ = try bench.submit_in(inner, Insert, .{ .id = 4 }, second_ns);
    _ = try bench.commit(inner, second_ns);
    _ = try bench.commit(late, second_ns);
    try bench.run_for(0);
    try expect_reasons(&bench, &.{ .deadline, .deadline, .deadline, .deadline }, &.{ reason, reason, reason, reason });
    // A request that the program cancels ends because of the program.
    const canceled = try bench.submit(Insert, .{ .id = 5 }, second_ns);
    try testing.expect(bench.pool.cancel(canceled, bench.network.now_ns));
    try bench.run_for(0);
    try expect_reasons(&bench, &.{.canceled}, &.{null});
    try bench.finish(0);
}

test "the reason stays as it is while the program holds it" {
    var config = fixtures.config;
    config.settings = &.{.{ .name = "search_path", .value = "shop" }};
    var bench: Bench = undefined;
    try bench.init(&config);
    const server = &bench.network.hosts[0].options;
    server.refused_setting = "search_path";
    _ = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_untaken(second_ns);
    const reason = (bench.pool.take() orelse return error.NoEvent).kind.failed.connect.?.server.?;
    try testing.expectEqualStrings("unrecognized configuration parameter", reason.message);
    server.refused_setting = null;
    server.needs_client_certificate = true;
    try bench.run_untaken(2 * second_ns);
    try testing.expectEqualStrings("connection requires a valid client certificate", bench.pool.status().last_failure.?.server.?.message);
    try testing.expectEqualStrings("unrecognized configuration parameter", reason.message);
    try bench.finish(0);
}

test "a statement behind another one on its connection says nothing of the connections that fail" {
    var bench: WideBench = undefined;
    try bench.start(&fixtures.config);
    const transaction = try bench.begin(fixtures.minute_ns);
    const first = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = first, .outcome = .in_transaction }});
    _ = try bench.submit_in(transaction, fixtures.InsertSlow, .{ .id = 2 }, fixtures.minute_ns);
    try bench.run_for(0);
    bench.network.hosts[0].kind = .down;
    for (1..fixtures.wide.connections + 1) |process_id| {
        if (process_id != bench.record.span.process_id.?) bench.network.session_of(@intCast(process_id)).crash();
    }
    try bench.run_for(second_ns);
    try testing.expect(bench.pool.status().busy == 1 and bench.pool.status().idle == 0);
    try testing.expectEqual(.connect, bench.pool.status().last_failure.?.cause);
    _ = try bench.submit_in(transaction, Insert, .{ .id = 3 }, second_ns);
    try bench.run_for(second_ns);
    try expect_reasons(&bench, &.{.deadline}, &.{null});
    bench.pool.abandon(transaction, bench.network.now_ns);
    try bench.finish(0);
}

test "a request for a replica names the kind of server that it waited for" {
    // The server is no replica, and it only reads. So it is good for neither kind of request.
    const Without = @FieldType(pool_module.Config, "without_replica");
    for ([_]Without{ .wait, .use_primary }, [_]pool_module.ConnectCause{ .not_replica, .not_primary }) |without_replica, cause| {
        var config = fixtures.config;
        config.without_replica = without_replica;
        var bench: ReplicatedBench = undefined;
        try bench.init(&config);
        bench.network.hosts[0].options.is_read_only = true;
        _ = try bench.pool.submit(fixtures.Select, .{}, &.{ .deadline_ns = second_ns, .server = .replica }, bench.network.now_ns);
        // A statement waits for the server of its transaction, before the deadline of that one and after it.
        const transaction = try bench.pool.begin(&.{ .deadline_ns = second_ns, .server = .replica }, bench.network.now_ns);
        _ = try bench.submit_in(transaction, Insert, .{ .id = 1 }, second_ns);
        try bench.run_for(second_ns);
        _ = try bench.submit_in(transaction, Insert, .{ .id = 2 }, second_ns);
        try bench.run_for(0);
        try expect_reasons(&bench, &.{ .deadline, .deadline, .deadline }, &.{ .{ .cause = cause }, .{ .cause = cause }, .{ .cause = cause } });
        bench.pool.abandon(transaction, bench.network.now_ns);
        try bench.finish(0);
    }
}

test "a request for a replica says why the others do not work, though the primary has not failed" {
    var config = fixtures.config;
    config.endpoints = &fixtures.endpoints;
    config.connect_ns = fixtures.minute_ns;
    for ([_]enum { works, loses_one, says_nothing }{ .works, .loses_one, .says_nothing }) |primary| {
        var bench: TwoPrimaryBench = undefined;
        try bench.init(&config);
        if (primary == .says_nothing) bench.network.hosts[0].kind = .silent;
        // The first of the two says nothing until the deadline, so it can still turn out to work.
        bench.network.hosts[1].kind = .silent;
        bench.network.hosts[2].kind = .down;
        try bench.run_for(0);
        if (primary == .loses_one) {
            bench.network.hosts[0].kind = .down;
            bench.network.session_of(1).crash();
        }
        _ = try bench.pool.submit(fixtures.Select, .{}, &.{ .deadline_ns = second_ns, .server = .replica }, bench.network.now_ns);
        try bench.run_for(second_ns);
        const status = bench.pool.status();
        const idle: u8 = switch (primary) {
            .works => 2,
            .loses_one => 1,
            .says_nothing => 0,
        };
        try testing.expectEqual(idle, status.idle);
        try testing.expectEqual(primary == .loses_one, status.last_failure != null);
        const failure = status.replicas.last_failure orelse return error.NoFailure;
        try expect_reasons(&bench, &.{.deadline}, &.{.{ .endpoint = failure.endpoint, .cause = failure.cause }});
        try bench.finish(0);
    }
}
