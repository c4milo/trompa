//! What a driver does on a reactor that other parts of the program use too, over a pool that asks for what a test says.
const std = @import("std");
const loopback = @import("loopback");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const ScriptedPool = @import("scripted_pool.zig").ScriptedPool;
const require_backend = @import("program.zig").require_backend;
const testing = std.testing;

const Driver = trompa_rotor.Driver(ScriptedPool, .{ .reactor = .attached });
const Reactor = rotor.Reactor(rotor.Loop);
const sockets_max = ScriptedPool.sockets_max;
/// The receive and the close of each connection.
const ends_max: u32 = constants.ends_per_connection * sockets_max;

const roomy_options: Reactor.Options = .{ .loop = .{ .operations = Driver.loop_operations } };
/// One operation at a time.
const small_options: Reactor.Options = .{ .loop = .{ .operations = 1, .entries = constants.small_ring_entries } };
threadlocal var roomy_memory: [Reactor.memory_bytes(&roomy_options)]u8 align(rotor.memory_alignment) = undefined;
threadlocal var small_memory: [Reactor.memory_bytes(&small_options)]u8 align(rotor.memory_alignment) = undefined;
threadlocal var program: Program = undefined;

const Program = struct {
    reactor: Reactor,
    group: rotor.SchedulingGroup,
    task: rotor.Task,
    /// Work of another part.
    other_group: rotor.SchedulingGroup,
    other_task: rotor.Task,
    /// An operation of another part.
    other: rotor.Completion,
    pool: ScriptedPool,
    driver: Driver,
    listener: rotor.Descriptor,
    operations: [ends_max]trompa.Operation,
    bytes: [sockets_max][1]u8,
    /// The task leaves the driver alone until this many events wait.
    waiting_least: usize,
    /// The most events that one run took.
    taken_most: usize,
    runs: usize,
    /// Whether a run paid for another count of events than it took.
    has_wrong_charge: bool,
    monotonic_ns: u64,

    fn init(self: *Program, memory: []align(rotor.memory_alignment) u8, options: *const Reactor.Options) !void {
        try require_backend();
        try self.reactor.init(memory, options);
        var events: [1]rotor.Event = undefined;
        _ = try self.reactor.tick(&events, 0);
        self.group = try self.reactor.reserve_scheduling_group(constants.group_shares_most);
        self.other_group = try self.reactor.reserve_scheduling_group(constants.group_shares);
        self.other_task = .init(Program, "other_task", on_other_task);
        self.task = .init(Program, "task", on_task);
        self.pool = .{};
        self.waiting_least = 0;
        self.taken_most = 0;
        self.runs = 0;
        self.has_wrong_charge = false;
        self.monotonic_ns = 0;
        self.listener = try rotor.sync.listen(&.ipv4(loopback.constants.loopback_ipv4, 0), .{ .backlog = sockets_max, .reuse_port = false });
        try self.driver.init(&self.pool, .{ .loop = self.reactor.shared(), .group = self.group, .task = &self.task });
    }

    fn on_task(self: *Program) void {
        const part = &self.driver.internal.part;
        if (part.count < self.waiting_least) return self.driver.wake();
        self.waiting_least = 0;
        const before = part.count;
        // rotor says what is left of the group's units only while another group waits.
        if (!self.reactor.is_scheduled(&self.other_task)) self.reactor.schedule_in(self.other_group, &self.other_task) catch unreachable;
        const budget_before = self.reactor.task_budget_left();
        self.driver.run(.{ .monotonic_ns = self.monotonic_ns, .unix_seconds = 0 });
        const taken = before - part.count;
        self.taken_most = @max(self.taken_most, taken);
        // rotor charged one unit for the run itself.
        if (budget_before - self.reactor.task_budget_left() != taken -| 1) self.has_wrong_charge = true;
        self.runs += 1;
        if (self.pool.closed()) self.driver.leave();
    }

    fn on_other_task(_: *Program) void {}

    fn on_other(_: *Program, _: rotor.Event) void {}

    /// Runs until `count` has what each socket asked for.
    fn run_until(self: *Program, count: *const usize) !void {
        for (0..limits.ticks_max) |_| {
            if (count.* == sockets_max) return;
            try self.tick();
        }
        return error.Stuck;
    }

    fn tick(self: *Program) !void {
        return self.tick_for(limits.tick_ns_max);
    }

    fn tick_for(self: *Program, wait_ns: u64) !void {
        var events: [limits.events_per_tick_max]rotor.Event = undefined;
        try testing.expectEqual(0, try self.reactor.tick(&events, wait_ns));
    }

    fn connect(self: *Program) !void {
        self.ask_connect(try self.port());
        try self.run_until(&self.pool.connected);
    }

    fn port(self: *const Program) !u16 {
        return (try rotor.sync.local_address(self.listener)).port;
    }

    fn ask_connect(self: *Program, to_port: u16) void {
        self.name_connects(to_port);
        self.ask(sockets_max);
    }

    /// Writes one connect for each socket.
    fn name_connects(self: *Program, to_port: u16) void {
        for (self.operations[0..sockets_max], 0..) |*operation, index| {
            operation.* = .{ .id = .{ .connection = @intCast(index), .kind = .connect }, .kind = .{ .connect = .{ .address = constants.loopback_ipv4, .port = to_port } } };
        }
    }

    /// Makes the pool ask for the first `count` operations.
    fn ask(self: *Program, count: usize) void {
        self.pool.operations = self.operations[0..count];
        self.driver.wake();
    }

    fn close(self: *Program) !void {
        self.ask_close();
        try self.run_until(&self.pool.closed_count);
    }

    fn ask_close(self: *Program) void {
        for (self.operations[0..sockets_max], 0..) |*operation, index| {
            operation.* = .{ .id = .{ .connection = @intCast(index), .kind = .close }, .kind = .close };
        }
        self.ask(sockets_max);
    }

    fn deinit(self: *Program) !void {
        rotor.sync.close_now(self.listener);
        // The other part still has its last run.
        if (self.reactor.is_scheduled(&self.other_task)) try self.tick_for(0);
        try testing.expectEqual(0, self.reactor.in_flight());
        try testing.expectEqual(0, self.reactor.tasks_queued());
        self.reactor.deinit();
    }
};

test "one run of an attached driver takes a bounded count of events, and the next run takes the rest" {
    try program.init(&roomy_memory, &roomy_options);
    try program.connect();
    for (program.operations[0..sockets_max], &program.bytes, 0..) |*operation, *bytes, index| {
        operation.* = .{ .id = .{ .connection = @intCast(index), .kind = .receive }, .kind = .{ .receive = bytes } };
    }
    program.ask(sockets_max);
    try program.tick();
    program.taken_most = 0;
    const runs_before = program.runs;
    program.ask_close();
    for (0..limits.ticks_max) |_| {
        if (program.pool.operations.len == 0) break;
        try program.tick();
    } else return error.Stuck;
    // Each close ends a receive too, and the task waits until all of them are there.
    program.waiting_least = ends_max - program.pool.closed_count - program.pool.failed;
    try program.run_until(&program.pool.closed_count);
    try testing.expectEqual(constants.attached_events_per_run, program.taken_most);
    try testing.expect(program.runs > runs_before + 1);
    try testing.expect(!program.has_wrong_charge);
    try program.deinit();
}

test "an attached driver starts operations before a tick, with no run of the task" {
    try program.init(&roomy_memory, &roomy_options);
    try program.tick();
    const runs_before = program.runs;
    program.name_connects(try program.port());
    program.pool.operations = program.operations[0..sockets_max];
    program.driver.start_operations(.{ .monotonic_ns = program.monotonic_ns, .unix_seconds = 0 });
    try testing.expectEqual(0, program.pool.operations.len);
    try testing.expectEqual(sockets_max, program.reactor.in_flight());
    try testing.expect(!program.reactor.is_scheduled(&program.task));
    try testing.expectEqual(runs_before, program.runs);
    try program.run_until(&program.pool.connected);
    try program.close();
    try program.deinit();
}

test "an operation of an attached driver goes again while the reactor has no place for it" {
    try program.init(&small_memory, &small_options);
    try program.connect();
    try program.close();
    try program.deinit();
}

test "an attached driver does nothing while the reactor has no place for its operation" {
    try program.init(&small_memory, &small_options);
    // Another part of the program has the one place.
    program.other = .init(Program, "other", Program.on_other);
    const long: rotor.Operation = .timer(0, std.time.ns_per_s, 0);
    var handles: [1]rotor.Handle = undefined;
    try testing.expectEqual(1, program.reactor.submit(&.{rotor.Completion.mark(&program.other, long)}, &handles));
    try program.tick();
    program.ask_connect(try program.port());
    try program.tick();
    const runs_before = program.runs;
    for (0..constants.quiet_ticks) |_| try program.tick();
    try testing.expectEqual(runs_before, program.runs);
    program.reactor.cancel(handles[0]);
    try program.run_until(&program.pool.connected);
    try program.close();
    try program.deinit();
}

test "an attached driver runs again at the deadline of its pool, and not before" {
    try program.init(&roomy_memory, &roomy_options);
    // The start of the driver makes the task run.
    try testing.expect(program.reactor.is_scheduled(&program.task));
    program.pool.deadline_ns = std.time.ns_per_ms * 5;
    try program.tick();
    const runs_before = program.runs;
    try testing.expectEqual(1, runs_before);
    const start_ns = program.reactor.now_ns();
    for (0..limits.ticks_max) |_| {
        if (program.runs > runs_before) break;
        try program.tick_for(constants.long_wait_ns);
    } else return error.Stuck;
    // The driver bounds the wait of the loop.
    try testing.expect(program.reactor.now_ns() - start_ns < constants.long_wait_ns);
    program.pool.deadline_ns = null;
    try testing.expect(program.reactor.now_ns() - start_ns >= std.time.ns_per_ms);
    for (0..constants.quiet_ticks) |_| try program.tick();
    try testing.expectEqual(runs_before + 1, program.runs);
    try program.connect();
    try program.close();
    try program.deinit();
}
