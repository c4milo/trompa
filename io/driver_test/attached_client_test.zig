//! A client on a reactor that other parts of the program use too. The servers of a test have a loop of their own, so
//! nothing but the client and the work of the test is on the reactor.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_program = @import("client_program.zig");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const testing = std.testing;

const Client = trompa_rotor.Client(client_program.attached_options);
const Reactor = rotor.Reactor(rotor.Loop);

const reactor_options: Reactor.Options = .{ .loop = .{ .operations = constants.attached_clients * Client.loop_operations } };
/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
threadlocal var reactor_memory: [Reactor.memory_bytes(&reactor_options)]u8 align(rotor.memory_alignment) = undefined;
threadlocal var servers: client_program.ClientProgram = undefined;
threadlocal var program: Program = undefined;

/// A client, and the task that the client makes run. The test calls `take` only after a run of it.
const Owner = struct {
    client: Client,
    task: rotor.Task,
    is_woken: bool,

    fn on_task(self: *Owner) void {
        self.is_woken = true;
    }

    fn start(self: *Owner) !void {
        return self.start_with(&servers.name_servers);
    }

    fn start_with(self: *Owner, name_servers: []const trompa_rotor.NameServer) !void {
        self.task = .init(Owner, "task", on_task);
        self.is_woken = false;
        try self.client.init(.{
            .io = testing.io,
            .loop = program.reactor.shared(),
            .group = program.group,
            .task = &self.task,
            .config = servers.config,
            .name_servers = name_servers,
        });
    }

    fn next(self: *Owner) !trompa.Event {
        for (0..limits.ticks_max) |_| {
            if (self.is_woken) {
                if (self.client.take()) |event| return event;
                self.is_woken = false;
            }
            try program.tick();
        }
        return error.Stuck;
    }

    fn expect_items(self: *Owner, token: u64) !void {
        const event = try self.next();
        try testing.expectEqual(token, event.token);
        for (constants.item_ids) |id| try testing.expectEqual(id, (try event.kind.rows.next(fixtures.Select)).?.id);
        try self.expect_done();
    }

    fn expect_done(self: *Owner) !void {
        try testing.expectEqual(trompa.Outcome.committed, (try self.next()).kind.done.outcome);
    }

    /// Runs some rounds in which neither the client nor the task of the program has work.
    fn expect_quiet(self: *Owner) !void {
        // What the client still does takes a few rounds.
        for (0..constants.quiet_ticks) |_| try program.tick();
        self.is_woken = false;
        const last_run_ns = self.client.internal.seen_loop_ns;
        for (0..constants.quiet_ticks) |_| try program.tick();
        try testing.expectEqual(last_run_ns, self.client.internal.seen_loop_ns);
        try testing.expect(!self.is_woken);
        // One clock counts, which the resolver has too.
        try testing.expectEqual(last_run_ns, self.client.internal.now.monotonic_ns);
    }

    /// Closes the client. The task runs once more when the client has left the reactor.
    fn stop(self: *Owner) !void {
        self.client.close();
        for (0..limits.ticks_max) |_| {
            if (self.client.closed()) break;
            self.is_woken = false;
            try program.tick();
        } else return error.Stuck;
        try testing.expect(self.is_woken);
        // A call after the end starts nothing.
        try testing.expect(!self.client.cancel(.none));
        try testing.expect(self.client.closed());
    }
};

/// A part of the program that has a poller.
const Part = struct {
    poller: rotor.Poller = .init(Part, "poller", on_poll),

    fn on_poll(_: *Part) rotor.WaitLimit {
        return .none;
    }
};

const Program = struct {
    reactor: Reactor,
    group: rotor.SchedulingGroup,
    owners: [constants.attached_clients]Owner,

    fn init(self: *Program) !void {
        try self.init_reactor(&reactor_options);
        // The first tick sets the clock of the reactor.
        var events: [1]rotor.Event = undefined;
        _ = try self.reactor.tick(&events, 0);
    }

    fn init_reactor(self: *Program, options: *const Reactor.Options) !void {
        try servers.init();
        try self.reactor.init(reactor_memory[0..Reactor.memory_bytes(options)], options);
        self.group = try self.reactor.reserve_scheduling_group(constants.group_shares);
    }

    /// One round of both loops. No event of a client comes to the program.
    fn tick(self: *Program) !void {
        var events: [limits.events_per_tick_max]rotor.Event = undefined;
        try testing.expectEqual(0, try self.reactor.tick(&events, limits.second_loop_ns_max));
        try servers.tick_for(.{}, 0);
    }

    fn add_parts(self: *Program, parts: []Part) !void {
        for (parts) |*part| try self.reactor.add_poller(&part.poller);
    }

    fn remove_parts(self: *Program, parts: []Part) void {
        for (parts) |*part| self.reactor.remove_poller(&part.poller);
    }

    fn deinit(self: *Program) !void {
        try testing.expectEqual(0, self.reactor.in_flight());
        try testing.expectEqual(0, self.reactor.tasks_queued());
        self.reactor.deinit();
        try servers.deinit(.{});
    }
};

test "an attached client finds its server by its name, and gives the program no event of the loop" {
    try program.init();
    const owner = &program.owners[0];
    // The memory of a client that has closed is the program's again.
    for (0..2) |_| {
        try owner.start();
        _ = try owner.client.submit(fixtures.Select, .{}, .{ .token = 7 });
        try owner.expect_items(7);
        try owner.stop();
    }
    try testing.expect(servers.name_server.questions > 0);
    try program.deinit();
}

test "an attached client that has nothing to do queues no task" {
    try program.init();
    const owner = &program.owners[0];
    try owner.start();
    // The start alone opens the connections, in the next tick.
    try testing.expect(program.reactor.is_scheduled(&owner.client.internal.task));
    for (0..limits.ticks_max) |_| {
        if (owner.client.status().idle > 0) break;
        try program.tick();
    } else return error.Stuck;
    try testing.expect(!owner.is_woken);
    _ = try owner.client.submit(fixtures.Select, .{}, .{});
    try owner.expect_items(0);
    try testing.expectEqual(null, owner.client.take());
    // The other connection still opens, and then nothing comes.
    var quiet_ticks: usize = 0;
    for (0..limits.ticks_max) |_| {
        quiet_ticks = if (owner.is_woken) 0 else quiet_ticks + 1;
        if (quiet_ticks == constants.quiet_ticks) break;
        owner.is_woken = false;
        try program.tick();
    } else return error.Stuck;
    try testing.expectEqual(constants.client_connections, owner.client.status().idle);
    try owner.stop();
    try program.deinit();
}

test "two attached clients on one reactor take their own events alone, with no tag" {
    try program.init();
    for (&program.owners) |*owner| try owner.start();
    for (&program.owners, 1..) |*owner, token| _ = try owner.client.submit(fixtures.Select, .{}, .{ .token = token });
    for (&program.owners, 1..) |*owner, token| try owner.expect_items(token);
    // One client closes, and the other goes on.
    try program.owners[0].stop();
    _ = try program.owners[1].client.submit(fixtures.Select, .{}, .{ .token = 3 });
    try program.owners[1].expect_items(3);
    try program.owners[1].stop();
    try program.deinit();
}

test "a request of an attached client ends at its time, when nothing else happens" {
    try program.init();
    const owner = &program.owners[0];
    try owner.start();
    _ = try owner.client.submit(fixtures.Select, .{}, .{});
    try owner.expect_items(0);
    const start_ns = client_program.now_ns();
    _ = try owner.client.submit(fixtures.SelectSlow, .{}, .{ .timeout = .fromMilliseconds(30) });
    try testing.expectEqual(trompa.Cause.deadline, (try owner.next()).kind.failed.cause);
    try testing.expect(client_program.now_ns() - start_ns < constants.request_ns);
    try owner.stop();
    try program.deinit();
}

test "each answer of the program to an event makes an attached client go on" {
    try program.init();
    servers.config.auth = .{ .token = .{ .form = .oauth } };
    servers.server.options.session.token = .{ .form = .oauth, .text = "token" };
    const owner = &program.owners[0];
    try owner.start();
    _ = try owner.client.submit(fixtures.Select, .{}, .{ .token = 7 });
    try testing.expect((try owner.next()).kind == .credential_wanted);
    try owner.client.set_token("token", .{});
    try owner.expect_items(7);
    // The rows after the first event wait for `more`.
    _ = try owner.client.submit(fixtures.Select, .{}, .{ .flow = .manual });
    const rows = try owner.next();
    try testing.expect(rows.kind == .rows);
    try testing.expect(owner.client.more(rows.handle));
    try owner.expect_done();
    try owner.stop();
    try program.deinit();
}

test "an attached client that closes with requests at work gives each one its end" {
    try program.init();
    const owner = &program.owners[0];
    try owner.start();
    for (0..constants.client_requests) |_| _ = try owner.client.submit(fixtures.SelectSlow, .{}, .{});
    for (0..constants.quiet_ticks) |_| try program.tick();
    try owner.stop();
    for (0..constants.client_requests) |_| try testing.expect(owner.client.take().?.kind == .failed);
    try testing.expectEqual(null, owner.client.take());
    try program.deinit();
}

test "an attached client goes on when a `take` that gives nothing frees the last event" {
    try program.init();
    const owner = &program.owners[0];
    try owner.start();
    _ = try owner.client.submit_load(fixtures.LoadItems, .{});
    const writer = (try owner.next()).kind.copy_writable;
    // The program fills the buffer later, and the client has nothing to do until then.
    try owner.expect_quiet();
    try testing.expect(try writer.put(fixtures.LoadItems, .{ .id = 1 }));
    writer.finish();
    try testing.expectEqual(null, owner.client.take());
    try owner.expect_done();
    try owner.stop();
    try program.deinit();
}

test "an attached client does nothing while an event waits for the program" {
    try program.init();
    const owner = &program.owners[0];
    try owner.start();
    for (0..constants.client_connections) |_| _ = try owner.client.submit(fixtures.Select, .{}, .{});
    try testing.expect((try owner.next()).kind == .rows);
    try owner.expect_quiet();
    owner.is_woken = true;
    var ended: usize = 0;
    while (ended < constants.client_connections) ended += @intFromBool((try owner.next()).kind == .done);
    try owner.stop();
    try program.deinit();
}

test "a reactor that refuses an attached client holds nothing of it" {
    try program.init_reactor(&reactor_options);
    const owner = &program.owners[0];
    try testing.expectError(error.ReactorHasNotTicked, owner.start());
    var events: [1]rotor.Event = undefined;
    _ = try program.reactor.tick(&events, 0);
    var parts: [limits.pollers_max]Part = @splat(.{});
    try program.add_parts(&parts);
    try testing.expectError(error.PollersFull, owner.start());
    try testing.expectEqual(0, program.reactor.in_flight());
    try testing.expectEqual(0, program.reactor.tasks_queued());
    program.remove_parts(&parts);
    try owner.start();
    try owner.stop();
    try program.deinit();
}

test "the program ends the reactor after an attached client whose resolver could not start" {
    // The receive of the first name server takes the one place.
    try program.init_reactor(&.{ .loop = .{ .operations = 1, .entries = constants.small_ring_entries } });
    var events: [1]rotor.Event = undefined;
    _ = try program.reactor.tick(&events, 0);
    const owner = &program.owners[0];
    try testing.expectError(error.ReceiveFailed, owner.start_with(&@as([constants.shared_name_servers]trompa_rotor.NameServer, @splat(servers.name_servers[0]))));
    try testing.expectEqual(1, program.reactor.in_flight());
    // The client has no poller there, so all of them fit.
    var parts: [limits.pollers_max]Part = @splat(.{});
    try program.add_parts(&parts);
    program.remove_parts(&parts);
    program.reactor.cancel_all();
    try program.reactor.drain(&events);
    // The sockets of such a resolver stay open until the process ends, as on a plain loop.
    owner.client.internal.resolver.close();
    try program.deinit();
}

test "the password that an attached client asked for makes it go on" {
    try program.init();
    const password = servers.config.auth.scram.password.?;
    servers.config.auth.scram.password = null;
    const owner = &program.owners[0];
    try owner.start();
    _ = try owner.client.submit(fixtures.Select, .{}, .{ .token = 7 });
    try testing.expect((try owner.next()).kind == .credential_wanted);
    try owner.expect_quiet();
    try owner.client.set_password(password);
    try owner.expect_items(7);
    try owner.stop();
    try program.deinit();
}
