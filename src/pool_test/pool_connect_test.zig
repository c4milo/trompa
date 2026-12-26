//! How a pool gets its connections and keeps them (docs/design.md §9 and §10).
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const pool_bench = @import("pool_bench.zig");
const Host = @import("network.zig").Host;
const Trusted = @import("trusted.zig").Trusted;
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const Bench = pool_bench.Bench(fixtures.small);
const Config = pool_module.Config;
const second_ns = pool_bench.second_ns;

const Select = fixtures.Select;
const Insert = fixtures.Insert;
const InsertSlow = fixtures.InsertSlow;

fn with_endpoints(count: usize) Config {
    var config = fixtures.config;
    config.endpoints = fixtures.endpoints[0..count];
    return config;
}

test "an idle connection asks the server whether it is there" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    const bytes_before = bench.network.sessions[0].server.input_bytes;
    try bench.run_for(9 * second_ns);
    // One Sync, and no SQL.
    try testing.expectEqual(bytes_before + "S\x00\x00\x00\x04".len, bench.network.sessions[0].server.input_bytes);
    try testing.expectEqual(1, bench.sessions_started());
    // The network drops each packet from now on, and nobody says so.
    bench.network.sockets[0].is_silent = true;
    try bench.run_for(3 * second_ns);
    try testing.expectEqual(2, bench.sessions_started());
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a connection ends at its age, and not while it works" {
    var config = fixtures.config;
    config.connection_age_ns = 100 * second_ns;
    var bench: Bench = undefined;
    try bench.start(&config);
    try bench.run_for(89 * second_ns);
    try testing.expectEqual(1, bench.sessions_started());
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, 2 * fixtures.slow_ns);
    try bench.run_for(12 * second_ns);
    try testing.expectEqual(1, bench.sessions_started());
    try bench.run_for(fixtures.slow_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(2, bench.sessions_started());
    try testing.expectEqual(1, bench.network.terminate_count);
    try bench.finish(0);
}

test "the server ends an idle connection, and the pool makes another one" {
    var bench: Bench = undefined;
    try bench.start(&fixtures.config);
    bench.network.crash();
    // A server that ends each session at once would otherwise see a new one at once.
    try bench.run_for(0);
    try testing.expectEqual(1, bench.sessions_started());
    try bench.run_for(fixtures.config.backoff_ns_min);
    try testing.expectEqual(2, bench.sessions_started());
    const handle = try bench.submit(Insert, .{ .id = 1 }, second_ns);
    try bench.run_for(0);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try bench.finish(0);
}

test "while no server works the pool waits longer each time, and a request keeps its place" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    const host = &bench.network.hosts[0];
    host.kind = .down;
    const early = try bench.submit(Insert, .{ .id = 1 }, 30 * second_ns);
    const late = try bench.submit(Select, .{}, 90 * second_ns);
    try bench.run_for(60 * second_ns);
    try bench.expect_finals(&.{.{ .handle = early, .cause = .deadline, .outcome = .not_committed }});
    // The waits are from nothing to a second, so about two tries go into each one.
    try testing.expect(host.attempts > 60 and host.attempts < 240);
    const failure = bench.pool.status().last_failure.?;
    try testing.expect(failure.endpoint == 0 and failure.cause == .connect and failure.server == null);
    host.kind = .up;
    try bench.run_for(second_ns);
    try bench.expect_finals(&.{.{ .handle = late, .outcome = .committed }});
    try testing.expectEqual(null, bench.pool.status().last_failure);
    try bench.finish(0);
}

test "a server that says nothing gets the time of its phase" {
    const Case = struct { kind: @FieldType(Host, "kind"), cause: pool_module.ConnectCause, wait_ns: u64 };
    const cases = [_]Case{
        .{ .kind = .silent, .cause = .connect, .wait_ns = fixtures.config.connect_ns },
        .{ .kind = .mute, .cause = .timeout, .wait_ns = fixtures.config.startup_ns },
    };
    for (cases) |case| {
        var bench: Bench = undefined;
        try bench.init(&fixtures.config);
        bench.network.hosts[0].kind = case.kind;
        try bench.run_for(case.wait_ns - 1);
        try testing.expectEqual(null, bench.pool.status().last_failure);
        try testing.expectEqual(1, bench.pool.status().starting);
        try bench.run_for(1);
        try testing.expectEqual(case.cause, bench.pool.status().last_failure.?.cause);
        try bench.finish(0);
    }
}

test "a name with no address is a failure of its own" {
    var config = fixtures.config;
    config.endpoints = &.{.{ .host = .{ .name = "nobody" } }};
    var bench: Bench = undefined;
    try bench.init(&config);
    try bench.run_for(0);
    try testing.expectEqual(.resolve, bench.pool.status().last_failure.?.cause);
    try bench.finish(0);
}

test "each address of a name gets a try" {
    for ([_]@FieldType(@import("network.zig").Host, "kind"){ .down, .silent }) |kind| {
        var bench: Bench = undefined;
        try bench.init(&fixtures.config);
        bench.network.addresses = &.{ 2, 1 };
        bench.network.hosts[2].kind = kind;
        try bench.run_for(if (kind == .silent) fixtures.config.connect_ns else 0);
        try testing.expectEqual(1, bench.pool.status().idle);
        try testing.expectEqual(1, bench.network.hosts[1].connections);
        // The cancel goes to the address that has the session, and not to the first one.
        const handle = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
        try bench.run_for(2 * second_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .not_committed }});
        try testing.expectEqual(2, bench.network.hosts[1].connections);
        try testing.expectEqual(1, bench.network.hosts[2].attempts);
        try bench.finish(0);
    }
}

test "a pool that closes tries no other address" {
    var bench: Bench = undefined;
    try bench.init(&fixtures.config);
    bench.network.addresses = &.{ 2, 1 };
    bench.network.hosts[2].kind = .silent;
    bench.network.faults.is_random = true;
    const slot = &bench.pool.internal.connections[0];
    // Short steps, so that the test sees the close of the first address before it ends.
    for (0..limits.rounds_max) |_| {
        if (slot.tries_next_address) break;
        _ = try bench.network.step(bench.network.now_ns + second_ns / 1000);
    }
    try testing.expect(slot.phase == .closing and slot.tries_next_address);
    try bench.finish(0);
    try testing.expectEqual(0, bench.network.hosts[1].attempts);
}

test "the pool goes to the next endpoint at once, and stays with the one that works" {
    var bench: Bench = undefined;
    try bench.init(&with_endpoints(3));
    const hosts = &bench.network.hosts;
    hosts[0].kind = .down;
    hosts[1].options.is_standby = true;
    try bench.run_for(0);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expect(hosts[0].attempts == 1 and hosts[1].connections == 1 and hosts[2].connections == 1);
    // The first endpoint works again, but the pool has no reason to go back.
    hosts[0].kind = .up;
    bench.network.crash();
    try bench.run_for(second_ns);
    try testing.expectEqual(2, hosts[2].connections);
    // The primary goes down, and the first endpoint is the next one.
    hosts[2].kind = .down;
    bench.network.crash();
    try bench.run_for(second_ns);
    try testing.expectEqual(1, hosts[0].connections);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a pool that takes any server stays with a standby" {
    var config = with_endpoints(2);
    config.require = .any;
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.is_standby = true;
    try bench.run_for(0);
    try testing.expectEqual(1, bench.network.hosts[0].connections);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
}

test "a primary that became a standby loses its connection" {
    var config = fixtures.config;
    for ([_]@FieldType(Config, "require"){ .primary, .any }) |require| {
        config.require = require;
        var bench: Bench = undefined;
        try bench.start(&config);
        const handle = try bench.pool.submit_dynamic("INSERT read only", &.{}, &bench.within(second_ns), bench.network.now_ns);
        try bench.run_for(second_ns);
        try bench.expect_finals(&.{.{ .handle = handle, .cause = .server, .outcome = .not_committed }});
        try testing.expectEqual(@as(u32, if (require == .primary) 2 else 1), bench.sessions_started());
        try bench.finish(0);
    }
}

const password = "pencil";
const login: sim.server_login.Options = .{ .password = password };

test "a transaction that only reads says nothing of the server" {
    for ([_]bool{ false, true }) |is_read_only| {
        var bench: Bench = undefined;
        try bench.start(&fixtures.config);
        const now_ns = bench.network.now_ns;
        const transaction = try bench.pool.begin(&.{ .deadline_ns = now_ns + second_ns, .is_read_only = is_read_only }, now_ns);
        const handle = try bench.submit_in(transaction, fixtures.InsertReadOnly, .{}, second_ns);
        try bench.run_for(0);
        const end = try bench.rollback(transaction, second_ns);
        try bench.run_for(second_ns);
        try bench.expect_finals(&.{
            .{ .handle = handle, .cause = .server, .outcome = .not_committed },
            .{ .handle = end, .outcome = .not_committed },
        });
        try testing.expectEqual(@as(u32, if (is_read_only) 1 else 2), bench.sessions_started());
        try bench.finish(0);
    }
}

test "after a failure one connection tries at a time" {
    var bench: pool_bench.Bench(fixtures.random) = undefined;
    try bench.init(&fixtures.config);
    bench.network.hosts[0].kind = .silent;
    try bench.run_for(0);
    try testing.expectEqual(fixtures.random.handshakes, bench.pool.status().starting);
    try bench.run_for(fixtures.config.connect_ns + fixtures.config.backoff_ns_min);
    try testing.expectEqual(1, bench.pool.status().starting);
    bench.network.hosts[0].kind = .up;
    try bench.run_for(3 * second_ns);
    try testing.expectEqual(fixtures.random.connections, bench.pool.status().idle);
    try bench.finish(0);
}

test "each session sends Terminate before its socket closes" {
    for (0..constants.few * constants.few) |seed| {
        var bench: pool_bench.Bench(fixtures.random) = undefined;
        try bench.start(&fixtures.config);
        bench.network.draw = .init(seed);
        bench.network.faults.is_random = true;
        try bench.finish(0);
        try testing.expectEqual(fixtures.random.connections + 1, bench.network.terminate_count);
    }
}

test "a new password is for the logins that come" {
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = "wrong", .iterations_min = 1 } };
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.login = login;
    try bench.run_for(second_ns);
    const failure = bench.pool.status().last_failure.?;
    try testing.expect(failure.cause == .server and failure.server.?.sqlstate == .invalid_password);
    try testing.expectError(error.PasswordNotAscii, bench.pool.set_password("contraseña"));
    try bench.pool.set_password("a much longer one");
    try bench.pool.set_password(password);
    const memory = &bench.pool.internal.credential;
    try testing.expectEqualStrings(password, memory[0..password.len]);
    try testing.expect(std.mem.allEqual(u8, memory[password.len..], 0));
    try bench.run_for(second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try bench.finish(0);
    try testing.expect(std.mem.allEqual(u8, memory, 0));
}

const WideBench = pool_bench.Bench(fixtures.wide);

test "the end of a cancel does not hide why the pool lacks a connection" {
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = password, .iterations_min = 1 } };
    var bench: WideBench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.login = login;
    try bench.run_for(second_ns);
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
    try bench.run_for(second_ns / 2);
    try bench.pool.set_password("wrong");
    bench.network.session_of(3).crash();
    for (0..constants.many) |_| {
        try bench.run_for(second_ns / constants.some);
        const failure = bench.pool.status().last_failure orelse continue;
        try testing.expectEqual(.invalid_password, failure.server.?.sqlstate);
    }
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .not_committed }});
    try testing.expect(bench.pool.status().last_failure != null);
    try bench.finish(0);
}

test "a pool wants its next turn at once while a login has more of its keys to derive" {
    var config = fixtures.config;
    config.auth = .{ .scram = .{ .password = password, .iterations_min = 1 } };
    var bench: Bench = undefined;
    try bench.init(&config);
    bench.network.hosts[0].options.login = login;
    bench.network.hosts[0].options.login.?.iterations = constants.slow_login_iterations;
    const slot = &bench.pool.internal.connections[0];
    for (0..limits.rounds_max) |_| {
        if (slot.is_deriving()) break;
        bench.network.is_quiet = false;
        _ = try bench.network.step(bench.network.now_ns);
    } else return error.Stuck;
    try testing.expectEqual(bench.network.now_ns, bench.pool.deadline());
    try bench.run_for(0);
    try bench.finish(0);
}

test "each session and each cancel uses TLS, and each has a handshake of its own" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var config = fixtures.config;
    trusted.configure(&config);
    for (0..constants.few) |seed| {
        // Two of them shake hands at one time.
        var bench: pool_bench.Bench(fixtures.random) = undefined;
        try bench.init(&config);
        trusted.serve(&bench.network);
        bench.network.draw = .init(seed);
        bench.network.faults.is_random = true;
        try bench.run_for(2 * second_ns);
        try testing.expect(bench.pool.status().idle == 3 and bench.sessions_started() == 4);
        // A cancel and two new sessions shake hands at one time.
        const slow = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
        try bench.run_for(second_ns - fixtures.config.backoff_ns_min);
        const idle = [_]u32{ 2, 3 };
        for (idle) |process_id| bench.network.session_of(process_id).crash();
        try bench.run_for(2 * second_ns);
        try bench.expect_finals(&.{.{ .handle = slow, .cause = .deadline, .outcome = .not_committed }});
        try testing.expectEqual(1, bench.network.cancels);
        try testing.expect(bench.pool.status().idle == 3 and bench.sessions_started() == 7);
        try bench.finish(0);
    }
}

test "a Unix socket gets no TLS, its cancel uses it too, and the next endpoint has TLS" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var config = fixtures.config;
    trusted.configure(&config);
    config.endpoints = &.{ .{ .host = .{ .socket_directory = "/run/pg0" } }, .{ .host = .{ .name = "db1" }, .server_name = sim.certificates.host } };
    var bench: Bench = undefined;
    try bench.init(&config);
    trusted.serve(&bench.network);
    try bench.run_for(0);
    try testing.expect(!bench.network.sessions[0].has_tls);
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, second_ns);
    try bench.run_for(2 * second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .cause = .deadline, .outcome = .not_committed }});
    try testing.expectEqual(1, bench.network.cancels);
    try testing.expectEqual(2, bench.network.hosts[0].connections);
    // The server on this machine stops.
    bench.network.hosts[0].kind = .down;
    bench.network.session_of(1).crash();
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expectEqual(1, bench.network.hosts[1].connections);
    try testing.expect(bench.network.session_of(bench.network.last_process_id).has_tls);
    try bench.finish(0);
}

test "a cancel that never asked leaves the connection to the next request" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var config = fixtures.config;
    trusted.configure(&config);
    var bench: WideBench = undefined;
    try bench.init(&config);
    trusted.serve(&bench.network);
    try bench.run_for(0);
    const handle = try bench.submit(InsertSlow, .{ .id = 1 }, fixtures.slow_ns - second_ns / 2);
    try bench.run_for(0);
    // The connection of the cancel gets no answer to its handshake, and the statement ends by itself.
    bench.network.hosts[0].kind = .mute;
    try bench.run_for(fixtures.slow_ns + second_ns);
    try bench.expect_finals(&.{.{ .handle = handle, .outcome = .committed }});
    try testing.expectEqual(3, bench.pool.status().idle);
    try testing.expectEqual(4, bench.sessions_started());
    try testing.expectEqual(0, bench.network.terminate_count);
    try bench.finish(0);
}

test "a login goes on when its texts fill the output" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var config = fixtures.config;
    trusted.configure(&config);
    config.startup_ns = fixtures.slow_ns;
    var bench: WideBench = undefined;
    var text = "a" ** fixtures.wide.output_bytes;
    for (0..text.len) |less| {
        config.application_name = text[less..];
        bench.init(&config) catch |err| {
            try testing.expectEqual(error.TextsTooLong, err);
            continue;
        };
        break;
    } else return error.NoLengthFits;
    trusted.serve(&bench.network);
    // Slow, so that a message still waits for the socket when the next one is due.
    bench.network.faults.is_random = true;
    try bench.run_for(fixtures.slow_ns / 2);
    try testing.expectEqual(3, bench.pool.status().idle);
    try bench.finish(0);
}

test "a certificate for another server says why the pool has no connection" {
    var trusted: Trusted = undefined;
    try trusted.load(.other_name);
    var config = fixtures.config;
    trusted.configure(&config);
    var bench: WideBench = undefined;
    try bench.init(&config);
    trusted.serve(&bench.network);
    try bench.run_for(second_ns);
    const failure = bench.pool.status().last_failure.?;
    try testing.expect(failure.cause == .tls and failure.tls != null);
    try testing.expectEqual(0, bench.pool.status().idle);
    try bench.finish(0);
}

test "a configuration that can never work fails before the first connection" {
    var bench: Bench = undefined;
    var config = fixtures.config;
    config.tls = .{ .pins = .{ .pins = &.{} } };
    try testing.expectError(error.InvalidTls, bench.init(&config));
    config = fixtures.config;
    config.application_name = "a" ** fixtures.small.output_bytes;
    try testing.expectError(error.TextsTooLong, bench.init(&config));
    config = fixtures.config;
    config.endpoints = &.{};
    try testing.expectError(error.InvalidEndpoints, bench.init(&config));
}
