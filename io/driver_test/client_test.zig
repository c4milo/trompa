//! What a client adds to the pool and its driver: the times, the names and the random bytes.
const builtin = @import("builtin");
const std = @import("std");
const cocuyo = @import("cocuyo");
const rotor = @import("rotor");
const sim = @import("sim");
const stdx = @import("stdx");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_program = @import("client_program.zig");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const testing = std.testing;
const Client = client_program.Client;

/// They are large, and one test runs at a time.
threadlocal var program: client_program.ClientProgram = undefined;
threadlocal var client: Client = undefined;
threadlocal var other: client_program.OtherClient = undefined;

test "a client finds its server by its name, and other parts of the program use the loop too" {
    try program.init();
    try client.init(program.client_options());
    _ = try client.submit(fixtures.Select, .{}, .{ .token = 7 });
    try program.expect_items(.{&client}, &client, 7);
    // One question for each family, for each connection.
    try testing.expectEqual(0, program.name_server.questions % 2);
    try testing.expect(program.name_server.questions > 0);
    try program.deinit(.{&client});
    try testing.expect(program.server.connections > 0);
}

test "two clients on one loop take their own events alone" {
    try program.init();
    try client.init(program.client_options());
    try other.init(program.client_options());
    const clients = .{ &client, &other };
    _ = try client.submit(fixtures.Select, .{}, .{ .token = 1 });
    _ = try other.submit(fixtures.Select, .{}, .{ .token = 2 });
    try program.expect_items(clients, &client, 1);
    try program.expect_items(clients, &other, 2);
    // One client closes, and the other goes on.
    client.close();
    for (0..limits.ticks_max) |_| {
        if (client.closed()) break;
        try program.tick(clients);
    } else return error.Stuck;
    _ = try other.submit(fixtures.Select, .{}, .{ .token = 3 });
    try program.expect_items(.{&other}, &other, 3);
    try program.deinit(.{&other});
}

test "a server on this machine needs no name server" {
    try program.init();
    program.endpoints[0].host = .{ .name = "localhost" };
    try client.init(program.client_options());
    try testing.expectEqual(.none, client.internal.resolver_phase);
    _ = try client.submit(fixtures.Select, .{}, .{});
    try program.expect_items(.{&client}, &client, 0);
    try program.deinit(.{&client});
    try testing.expectEqual(0, program.name_server.questions);
}

test "a client puts its thread in the mode that AES needs on arm64" {
    const features = stdx.platform.CpuFeatures.detect();
    if (builtin.cpu.arch != .aarch64 or !features.dit) return error.SkipZigTest;
    try program.init();
    try testing.expect(stdx.platform.set_data_independent_timing(features, false));
    try client.init(program.client_options());
    try testing.expect(stdx.platform.data_independent_timing(features));
    try program.deinit(.{&client});
}

/// A clock that stands still, but for what a test adds. It counts the reads of the date.
threadlocal var clock_ns: i96 = 0;
threadlocal var dates_read: usize = 0;

fn give_time(_: ?*anyopaque, clock: std.Io.Clock) std.Io.Timestamp {
    if (clock == .real) dates_read += 1;
    return .{ .nanoseconds = clock_ns };
}

test "a client reads the date once a second, and not in each round" {
    try program.init();
    var vtable = testing.io.vtable.*;
    vtable.now = give_time;
    var options = program.client_options();
    options.io.vtable = &vtable;
    clock_ns = std.Io.Clock.awake.now(testing.io).nanoseconds;
    dates_read = 0;
    try client.init(options);
    for ([_]i96{ 0, 0, std.time.ns_per_s - 1, 1, 0 }, [_]usize{ 1, 1, 1, 2, 2 }) |passed_ns, dates| {
        clock_ns += passed_ns;
        try program.tick(.{&client});
        try testing.expectEqual(dates, dates_read);
    }
    try program.deinit(.{&client});
}

test "each kind of request reaches the server" {
    try program.init();
    try client.init(program.client_options());
    const clients = .{&client};
    _ = try client.submit_dynamic("SELECT items", &.{}, .{ .token = 1, .flow = .manual });
    const first = try program.next(clients, &client);
    try testing.expect(first.kind == .rows and first.token == 1);
    try testing.expect(client.more(first.handle));
    try program.expect_done(clients, &client, .committed);
    _ = try client.submit_batch(.{ .{ fixtures.Insert, .{ .text = "a" } }, .{ fixtures.Insert, .{ .text = "b" } } }, .{});
    try program.expect_done(clients, &client, .committed);
    const waiting = try client.submit_script("INSERT standby", .{});
    try program.wait_for_commit(clients, fixtures.standby_place);
    try testing.expect(client.cancel(waiting));
    const committed = (try program.next(clients, &client)).kind.done;
    try testing.expect(committed.outcome == .committed and committed.warning != null);

    const kept = try client.begin(.{ .isolation = .serializable, .is_read_only = false });
    _ = try client.submit_in(kept, fixtures.Insert, .{ .text = "c" }, .{});
    _ = try client.commit(kept, .{});
    try program.expect_done(clients, &client, .in_transaction);
    try program.expect_done(clients, &client, .committed);
    const dropped = try client.begin(.{});
    _ = try client.rollback(dropped, .{});
    try program.expect_done(clients, &client, .not_committed);
    client.abandon(try client.begin(.{}));

    const slow = try client.submit(fixtures.SelectSlow, .{}, .{});
    try testing.expect(client.cancel(slow));
    try testing.expectEqual(trompa.Cause.canceled, (try program.next(clients, &client)).kind.failed.cause);
    try testing.expectError(error.PasswordNotAscii, client.set_password("\xff"));
    try program.deinit(clients);
    try testing.expectEqual(3, program.server.database.committed[fixtures.insert_place]);
}

test "a load and a COPY take the options of the program" {
    try program.init();
    try client.init(program.client_options());
    const clients = .{&client};
    const transaction = try client.begin(.{});
    _ = try client.submit_load(fixtures.LoadItems, .{ .token = 1, .flow = .manual, .transaction = transaction });
    const first = try program.next(clients, &client);
    try testing.expectEqual(1, first.token);
    try testing.expect(try first.kind.copy_writable.put(fixtures.LoadItems, .{ .id = 1 }));
    // The next event waits for the program.
    for (0..constants.quiet_ticks) |_| {
        try testing.expectEqual(null, client.take());
        try program.tick(clients);
    }
    try testing.expect(client.more(first.handle));
    (try program.next(clients, &client)).kind.copy_writable.finish();
    try program.expect_done(clients, &client, .in_transaction);
    _ = try client.commit(transaction, .{});
    try program.expect_done(clients, &client, .committed);
    try testing.expectEqual(1, program.server.database.committed[fixtures.load_place]);

    _ = try client.submit_copy(fixtures.copy_items, .{ .token = 2 });
    const event = try program.next(clients, &client);
    try testing.expectEqual(2, event.token);
    for ([_][]const u8{ "1\n", "2\n" }) |line| try testing.expectEqualStrings(line, event.kind.copy_data.next().?);
    try program.expect_done(clients, &client, .committed);
    // The program has no rows, so the load ends at its timeout.
    const start_ns = client_program.now_ns();
    _ = try client.submit_load(fixtures.LoadItems, .{ .timeout = .fromMilliseconds(30) });
    try testing.expect((try program.next(clients, &client)).kind == .copy_writable);
    try testing.expectEqual(trompa.Cause.deadline, (try program.next(clients, &client)).kind.failed.cause);
    try testing.expect(client_program.now_ns() - start_ns < constants.request_ns);
    try program.deinit(clients);
}

test "a client receives a channel, and again after it lost the server" {
    try program.init();
    try client.init(program.client_options());
    const clients = .{&client};
    const handle = try client.listen(fixtures.channel, .{ .token = 3 });
    for (0..2) |_| {
        const first = try program.next(clients, &client);
        try testing.expect(first.handle == handle and first.token == 3 and first.kind == .listening);
        try testing.expect(client.status().is_listener_ready);
        program.server.database.notify(fixtures.channel, "new", constants.other_process);
        const second = try program.next(clients, &client);
        try testing.expectEqualDeep(trompa.Notification{ .process_id = constants.other_process, .channel = fixtures.channel, .payload = "new" }, second.kind.notification.*);
        program.end_sessions();
    }
    try testing.expect((try program.next(clients, &client)).kind == .listening);
    try testing.expectError(error.AlreadyListening, client.listen(fixtures.channel, .{}));
    try testing.expect(client.cancel(handle));
    try testing.expectEqual(trompa.Cause.canceled, (try program.next(clients, &client)).kind.failed.cause);
    try program.deinit(clients);
}

test "a client asks for a token, and asks again when its time has passed" {
    try program.init();
    program.config.auth = .{ .token = .{ .form = .oauth } };
    program.server.options.session.token = .{ .form = .oauth, .text = "token-2" };
    try client.init(program.client_options());
    const clients = .{&client};
    const handle = try client.submit(fixtures.Select, .{}, .{ .token = 7 });
    try testing.expect((try program.next(clients, &client)).kind == .credential_wanted);
    try client.set_token("token-1", .{ .valid_for = .zero });
    try testing.expect((try program.next(clients, &client)).kind == .credential_wanted);
    try testing.expectEqual(0, program.server.connections);
    try testing.expect(client.status().wants_credential);
    try client.set_token("token-2", .{ .valid_for = .fromSeconds(60) });
    try program.expect_items(clients, &client, 7);
    try testing.expect(!client.cancel(handle));
    try testing.expectError(error.LoginTakesNoPassword, client.set_password("token-2"));
    try program.deinit(clients);
}

const loop_options: rotor.Loop.Options = .{ .operations = Client.loop_operations + 1 };
threadlocal var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;
threadlocal var loop: rotor.Loop = undefined;
threadlocal var endpoints: [1]trompa.Endpoint = undefined;

/// Starts the client on a loop that has nothing else. Its server takes no connection.
fn init_alone(name: []const u8) !void {
    try @import("program.zig").require_backend();
    try loop.init(&loop_memory, &loop_options);
    // The port of a socket that is closed again, so nothing listens there.
    const listener = try rotor.sync.listen(&.ipv4(constants.loopback_ipv4.bytes[0..rotor.Address.ipv4_bytes].*, 0), .{ .backlog = 1, .reuse_port = false });
    endpoints = .{.{ .host = .{ .name = name }, .port = (try rotor.sync.local_address(listener)).port }};
    rotor.sync.close_now(listener);
    try client.init(options_alone());
}

fn options_alone() trompa_rotor.InitOptions {
    return .{ .io = testing.io, .loop = &loop, .config = .{ .endpoints = &endpoints, .user = "app", .auth = .trust, .tls = .cleartext } };
}

fn finish_alone() !void {
    try client.finish();
    try testing.expect(client.closed());
    try testing.expectEqual(0, loop.in_flight());
    loop.deinit();
}

test "a client shows its certificate, and takes another one while it runs" {
    try program.init();
    program.server.options.session.needs_client_certificate = true;
    program.server.options.tls.?.options.clients = .{ .anchors = program.config.tls.verify.anchors };
    program.config.client_certificate = shown(.client_expired);
    try client.init(program.client_options());
    for (0..limits.ticks_max) |_| {
        if (client.status().last_failure != null) break;
        try program.tick(.{&client});
    } else return error.Stuck;
    try testing.expectEqual(.certificate_expired, client.status().last_failure.?.tls.?.alert);
    try testing.expectError(error.InvalidClientCertificate, client.set_client_certificate(.{ .certificates = "", .key = "" }));
    try client.set_client_certificate(shown(.for_a_client));
    _ = try client.submit(fixtures.Select, .{}, .{});
    try program.expect_items(.{&client}, &client, 0);
    try program.deinit(.{&client});
}

fn shown(name: sim.certificates.Name) trompa.ClientCertificate {
    return .{ .certificates = name.chain(), .key = name.key() };
}

test "a wait gives each event, and then null until the next request" {
    try init_alone("127.0.0.1");
    try testing.expectEqual(null, try client.wait());
    const transaction = try client.begin(.{ .timeout = .fromSeconds(5) });
    for (0..2) |_| {
        // Each slot for a request is free again.
        const start_ns = client_program.now_ns();
        for (0..3) |token| _ = try client.submit(fixtures.Select, .{}, .{ .token = token, .timeout = .fromMilliseconds(30) });
        for (0..3) |_| try testing.expectEqual(trompa.Cause.deadline, (try client.wait()).?.kind.failed.cause);
        const spent_ns = client_program.now_ns() - start_ns;
        try testing.expect(spent_ns >= 30_000_000 and spent_ns < fixtures.second_ns);
        try testing.expectEqual(null, try client.wait());
    }
    try testing.expectEqual(trompa.ConnectCause.connect, client.status().last_failure.?.cause);
    client.abandon(transaction);
    try finish_alone();
}

test "a transaction ends when its timeout has passed" {
    try init_alone("127.0.0.1");
    const transaction = try client.begin(.{ .timeout = .fromMilliseconds(1) });
    _ = try client.submit_in(transaction, fixtures.Select, .{}, .{ .timeout = .fromSeconds(5) });
    try testing.expectEqual(trompa.Cause.deadline, (try client.wait()).?.kind.failed.cause);
    _ = try client.commit(transaction, .{});
    try testing.expectEqual(trompa.Outcome.not_committed, (try client.wait()).?.kind.failed.outcome);
    try finish_alone();
}

test "a transaction inside another one fails, and the outer one commits" {
    try program.init();
    try client.init(program.client_options());
    const outer = try client.begin(.{});
    const inner = try client.begin_in(outer);
    try testing.expectError(error.NestedTransactionOpen, client.commit(outer, .{}));
    const failing = try client.submit_in(inner, fixtures.InsertTwice, .{}, .{});
    const inner_end = try client.commit(inner, .{});
    _ = try client.submit_in(outer, fixtures.Insert, .{ .text = "a" }, .{});
    _ = try client.commit(outer, .{});
    for ([_]trompa.Handle{ failing, inner_end }) |handle| {
        const event = try program.next(.{&client}, &client);
        try testing.expectEqual(handle, event.handle);
        try testing.expectEqual(trompa.Outcome.not_committed, event.kind.failed.outcome);
    }
    try program.expect_done(.{&client}, &client, .in_transaction);
    try program.expect_done(.{&client}, &client, .committed);
    try program.deinit(.{&client});
}

test "a wait on a loop that has something else fails, and the time is that of the tick" {
    try init_alone("127.0.0.1");
    const wait_ns = 2_000_000;
    try testing.expectEqual(1, loop.submit(&.{.timer(constants.other_tag, wait_ns, 0)}, &.{}));
    _ = try client.submit(fixtures.Select, .{}, .{ .timeout = .fromSeconds(5) });
    try testing.expectError(error.EventOfAnotherPart, client.wait());

    try testing.expectEqual(1, loop.submit(&.{.timer(constants.other_tag, wait_ns, 0)}, &.{}));
    var events: [1]rotor.Event = undefined;
    const before_ns = for (0..limits.ticks_max) |_| {
        const tick_starts_ns = client_program.now_ns();
        loop.wait_until(client.drive());
        const count = try loop.tick(&events, limits.tick_ns_max);
        if (count == 1 and !client.apply(events[0])) break tick_starts_ns;
    } else return error.Stuck;
    const ticked_ns = client.internal.now.monotonic_ns;
    try testing.expect(ticked_ns >= before_ns);
    // Another event of the same tick has the same time.
    try testing.expect(!client.apply(events[0]));
    try testing.expectEqual(ticked_ns, client.internal.now.monotonic_ns);
    try finish_alone();
}

test "a wait that fails loses no event of the client" {
    try init_alone("127.0.0.1");
    _ = try client.submit(fixtures.Select, .{}, .{ .timeout = .fromSeconds(5) });
    // The client asks for the address first. Then it has connections for the next tick.
    var events: [1]rotor.Event = undefined;
    for (0..limits.ticks_max) |_| {
        loop.wait_until(client.drive());
        if (loop.in_flight() > 0) break;
        try testing.expectEqual(0, try loop.tick(&events, 0));
    } else return error.Stuck;
    // A tick gives a timer that is due before the events of sockets. So on Linux, the refusals of the server come behind
    // it. kqueue can give them one tick later.
    try testing.expectEqual(1, loop.submit(&.{.timer(constants.other_tag, 0, 0)}, &.{}));
    try testing.expectError(error.EventOfAnotherPart, client.wait());
    // This ends only when the client has each of its events.
    try finish_alone();
}

test "a client reads the machine's name servers when it has a name and the program gives none" {
    try init_alone("db.invalid");
    try testing.expect(client.internal.resolver.config.servers.len > 0);
    // It closes before it asks, so nothing leaves the machine.
    try finish_alone();
}

test "a client whose start fails keeps no password and no key" {
    try init_alone("127.0.0.1");
    try client.finish();
    var options = options_alone();
    endpoints[0].host = .{ .name = "db.invalid" };
    options.config.auth = .{ .scram = .{ .password = "secret" } };
    options.config.tls = .{ .pins = .{ .pins = &.{@splat(1)} } };
    options.config.client_certificate = shown(.for_a_client);
    // The pool has both when the client reads the names of the machine.
    var vtable = testing.io.vtable.*;
    vtable.dirOpenFile = refuse_file;
    options.io.vtable = &vtable;
    try testing.expectError(error.AccessDenied, client.init(options));
    const pool = &client.internal.pool.internal;
    try testing.expect(std.mem.allEqual(u8, &pool.credential, 0));
    try testing.expect(pool.identities[0].kind == .none);
    loop.deinit();
}

fn refuse_file(_: ?*anyopaque, _: std.Io.Dir, _: []const u8, _: std.Io.Dir.OpenFileOptions) std.Io.File.OpenError!std.Io.File {
    return error.AccessDenied;
}

test "a client takes as many name servers as cocuyo" {
    const name_servers: [cocuyo.limits.servers_max + 1]trompa_rotor.NameServer = @splat(.{ .address = constants.loopback_ipv4 });
    try init_alone("127.0.0.1");
    try client.finish();
    var options = options_alone();
    options.name_servers = &name_servers;
    try testing.expectError(error.TooManyNameServers, client.init(options));
    options.name_servers = name_servers[1..];
    try client.init(options);
    try finish_alone();
}
