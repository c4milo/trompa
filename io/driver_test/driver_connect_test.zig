//! How connections start and end on real sockets.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const Program = @import("program.zig").Program;
const testing = std.testing;

/// It is large, and one test runs at a time.
threadlocal var program: Program = undefined;

test "a request over TLS gets its rows, and the pool sends Terminate when it closes" {
    try program.init(.{ .is_secure = true });
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.wait_for_connections(3);
    try program.close_with_terminates(3);
    try program.deinit();
    try testing.expectEqual(3, program.server.connections);
    try testing.expectEqual(3, program.server.terminate_count);
    try testing.expectEqual(0, program.name_server.questions);
}

test "a name leads to its server, and an address that takes no connection does not stop it" {
    // Nothing listens on the port over IPv6, whether or not the machine has it. The pool tries it first.
    try program.init(.{ .has_name = true, .is_secure = true, .names = .{ .name = "db.test", .ipv4 = .{ 127, 0, 0, 1 }, .ipv6 = [_]u8{0} ** 15 ++ .{1} } });
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.wait_for_connections(3);
    try program.deinit();
    try testing.expectEqual(3, program.server.connections);
    // One for each family, for each connection.
    try testing.expectEqual(6, program.name_server.questions);
}

test "a server on IPv6 takes the connections" {
    program.init(.{ .is_ipv6 = true }) catch |err| return switch (err) {
        // A machine can have no IPv6.
        error.AddressNotAvailable, error.AddressFamilyUnsupported => error.SkipZigTest,
        else => err,
    };
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.deinit();
}

test "a server with a Unix socket takes the connections, and checks the password with no TLS" {
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    var text: [limits.directory_bytes_max]u8 = undefined;
    const path = try std.fmt.bufPrint(&text, ".zig-cache/tmp/{s}", .{&directory.sub_path});
    try program.init(.{ .socket_directory = path, .is_secure = true });
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.wait_for_connections(3);
    try program.close_with_terminates(3);
    try program.deinit();
    try testing.expectEqual(3, program.server.connections);
}

test "a directory with no Unix socket in it is a failure of the connect" {
    try program.init(.{});
    program.endpoints[0] = .{ .host = .{ .socket_directory = "/no/such/directory" } };
    const failure = try program.wait_for_failure();
    try testing.expectEqual(trompa.ConnectCause.connect, failure.cause);
    try program.deinit();
}

test "a name with no address, and a text that is no name, are failures of the resolve" {
    for ([_][]const u8{ "other.test", "a..b" }) |name| {
        try program.init(.{ .has_name = true, .name = name });
        const failure = try program.wait_for_failure();
        try testing.expectEqual(trompa.ConnectCause.resolve, failure.cause);
        try program.deinit();
        try testing.expectEqual(0, program.server.connections);
    }
}

test "a pool that closes while it waits for a name closes at once" {
    try program.init(.{ .has_name = true, .names = .{ .name = "db.test", .is_silent = true } });
    for (0..limits.ticks_max) |_| {
        if (program.name_server.questions >= 2) break;
        try program.tick();
    } else return error.Stuck;
    try testing.expectEqual(2, program.pool.status().starting);
    const start_ns = program.now().monotonic_ns;
    try program.deinit();
    try testing.expect(program.now().monotonic_ns - start_ns < fixtures.second_ns);
}

test "a pool that closes while it connects closes at once" {
    try program.init(.{});
    // The loop has the connects, and no tick has run.
    program.driver.drive(program.now());
    try testing.expectEqual(2, program.pool.status().starting);
    try program.deinit();
}

test "an address that takes no connection is a failure of the connect, and the pool tries again" {
    try program.init(.{});
    const port = program.endpoints[0].port;
    // The port of a socket that is closed again, so nothing listens there.
    const listener = try rotor.sync.listen(&.ipv4(.{ 127, 0, 0, 1 }, 0), .{ .backlog = 1, .reuse_port = false });
    program.endpoints[0].port = (try rotor.sync.local_address(listener)).port;
    rotor.sync.close_now(listener);
    const failure = try program.wait_for_failure();
    try testing.expectEqual(trompa.ConnectCause.connect, failure.cause);
    program.endpoints[0].port = port;
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.deinit();
}

test "a socket that the system does not give is a failure of the connect, and the loop does not wait" {
    try program.init(.{});
    const limits_before = try std.posix.getrlimit(.NOFILE);
    try std.posix.setrlimit(.NOFILE, .{ .cur = 0, .max = limits_before.max });
    program.driver.drive(program.now());
    try std.posix.setrlimit(.NOFILE, limits_before);
    try testing.expectEqual(rotor.WaitLimit.now, program.driver.limit());
    const failure = try program.wait_for_failure();
    try testing.expectEqual(trompa.ConnectCause.connect, failure.cause);
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.deinit();
}

test "a pool with a name needs a resolver" {
    try program.init(.{ .has_name = true });
    const Driver = trompa_rotor.Driver(fixtures.Pool, .{});
    var driver: Driver = undefined;
    try testing.expectError(error.NameNeedsResolver, driver.init(&program.pool, &program.loop));
    var other: fixtures.Driver = undefined;
    try testing.expectError(error.NameNeedsResolver, other.init(&program.pool, &program.loop));
    try program.deinit();
}
