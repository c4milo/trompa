//! What runs a pool on a rotor loop (docs/design.md §4). It opens the sockets, starts each operation that the pool asks
//! for, and says how each one ended. `client.zig` uses it, and gives it the time and the names.
//!
//! A program can use it without the client, to give the time and the names itself. In each round of its loop, the program:
//!
//! 1. calls `drive`, after its last call to the pool,
//! 2. gives `limit` to the loop's `wait_until`, and ticks,
//! 3. gives each event to `apply`, which returns false for an event of another part,
//! 4. takes the events of the pool.
//!
//! With the option `.reactor = .attached`, the driver joins a rotor reactor of the program. The program then has a task, which calls `run`.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const trompa = @import("trompa");
const constants = @import("constants.zig");
const KnownNames = @import("known_names.zig").KnownNames;
const limits = @import("limits.zig");
const names_module = @import("names.zig");
const send_now = @import("send_now.zig").send_now;
const shared_buffers = @import("shared_buffers.zig");
const driver_reactor = @import("driver_reactor.zig");
const Kind = @FieldType(trompa.OperationId, "kind");

pub const DriverOptions = struct {
    /// What finds the addresses of an endpoint that is a name, such as cocuyo's `cocuyo_rotor.Resolver(...)`. The
    /// driver needs `start`, `cancel`, `apply` and `take` of it.
    Resolver: type = void,
    /// The high half of the `user_data` of each operation. No other part of the program uses it on the same loop.
    tag: u32 = constants.tag_default,
    /// Who gives the driver its events: the program, or the program's reactor that the driver is attached to.
    reactor: driver_reactor.Kind = .hosted,
};

/// What runs a pool of the type `Pool`. It does not move after `init`. The loop holds nothing of
/// it once the pool has `closed`, and on a reactor once it has called `leave` too.
pub fn Driver(comptime Pool: type, comptime options: DriverOptions) type {
    comptime assert(Pool.addresses_max == limits.family_addresses_max);
    return struct {
        const Self = @This();
        const Resolver = options.Resolver;
        const Started = driver_reactor.Started(options.reactor);

        /// For trompa alone.
        internal: Internal,

        /// The most operations that the driver has in the loop. `Loop.Options.operations` has space for them, and
        /// for those of the resolver and of the program. In a loop with less space, an operation waits.
        pub const loop_operations: u32 = Pool.operations_max;

        const Internal = struct {
            const Resolver = options.Resolver;
            const tag = options.tag;
            const kind = options.reactor;

            pool: *Pool,
            loop: *driver_reactor.Loop(options.reactor),
            /// What the driver has on a reactor. It is empty with `.hosted`.
            part: driver_reactor.Part(options.reactor, Pool.sockets_max),
            resolver: ?*options.Resolver,
            /// The names that need no resolver.
            known: ?*const KnownNames,
            operations: [Pool.operations_max]trompa.Operation = undefined,
            sockets: [Pool.sockets_max]Socket = @splat(.{}),
            names: [Pool.sockets_max]names_module.Name(names_module.HandleOf(options.Resolver)) = @splat(.{}),
            /// What the loop has not taken yet, in order.
            waiting: [Pool.operations_max]rotor.Operation = undefined,
            waiting_count: usize = 0,
            shared: shared_buffers.SharedBuffers = .{},
            poller: if (options.reactor == .attached) rotor.Poller else void = undefined,
            /// The time of the last `drive`, on the program's clock and on the loop's.
            seen_ns: u64 = 0,
            seen_loop_ns: u64 = 0,

            fn on_poll(self: *@This()) rotor.WaitLimit {
                return poll(self);
            }
        };

        /// Fails when an endpoint is a name.
        pub fn init(self: *Self, pool: *Pool, loop: driver_reactor.InitLoop(options.reactor)) (error{NameNeedsResolver} || driver_reactor.StartError(options.reactor))!void {
            if (pool.has_names()) return error.NameNeedsResolver;
            return start_alone(self, pool, loop, null);
        }

        /// The resolver runs on the same loop, and it serves this driver alone. The program still starts and ends
        /// it. It needs space for two questions for each connection.
        pub fn init_with_resolver(self: *Self, pool: *Pool, loop: driver_reactor.InitLoop(options.reactor), resolver: *Resolver) Started {
            comptime if (Resolver == void) @compileError("trompa: `DriverOptions.Resolver` names the type of the resolver");
            return start_alone(self, pool, loop, resolver);
        }

        /// For the client, which knows some names itself. Without a resolver, it knows each name of the endpoints. On a reactor,
        /// the client then calls `wake`, and the first run opens the connections. `undo_start` takes a start back before that.
        pub fn start(self: *Self, pool: *Pool, loop: driver_reactor.InitLoop(options.reactor), resolver: ?*Resolver, known: ?*const KnownNames) Started {
            self.internal = .{ .pool = pool, .loop = if (options.reactor == .hosted) loop else loop.loop, .part = undefined, .resolver = resolver, .known = known };
            return join(&self.internal, loop);
        }

        pub fn undo_start(self: *Self) void {
            self.internal.part.leave();
        }

        /// Starts what the pool needs now.
        pub fn drive(self: *Self, now: trompa.Now) void {
            comptime driver_reactor.require(options.reactor, .hosted, "drive");
            run_turn(&self.internal, now);
        }

        /// Takes one event of the loop. False when it belongs to another part of the program.
        pub fn apply(self: *Self, event: rotor.Event, now: trompa.Now) bool {
            comptime driver_reactor.require(options.reactor, .hosted, "apply");
            const id = id_of(options.tag, event) orelse return apply_to_resolver(&self.internal, event, now);
            end_operation(&self.internal, id, event, now);
            return true;
        }

        /// How long the loop can wait, when nothing ends before.
        pub fn limit(self: *const Self) rotor.WaitLimit {
            comptime driver_reactor.require(options.reactor, .hosted, "limit");
            return limit_of(&self.internal);
        }

        /// The work of the program's task on a reactor: some events of the driver, and what the pool needs then. It makes
        /// the task run again when more events wait, and when the pool has something to do at a later time.
        pub fn run(self: *Self, now: trompa.Now) void {
            comptime driver_reactor.require(options.reactor, .attached, "run");
            run_attached(&self.internal, now);
        }

        /// Makes the program's task run on a reactor. The program calls it after each other call to the pool.
        pub fn wake(self: *Self) void {
            self.internal.part.wake();
        }

        /// Starts what the pool has to do now. The program can call it before a tick, in place of `wake`, once it called the
        /// pool. A task runs only after the wait of a tick, so `wake` costs one more tick.
        pub fn start_operations(self: *Self, now: trompa.Now) void {
            comptime driver_reactor.require(options.reactor, .attached, "start_operations");
            run_turn(&self.internal, now);
        }

        /// Takes the driver off a reactor, once the pool has `closed`. The program calls it in its task, after `run`. The task
        /// can run once more, for the resolver, and a second call does nothing.
        pub fn leave(self: *Self) void {
            comptime driver_reactor.require(options.reactor, .attached, "leave");
            assert(self.internal.pool.closed());
            self.internal.part.leave();
        }
    };
}

/// The start of a driver that has no client.
fn start_alone(driver: anytype, pool: anytype, loop: anytype, resolver: anytype) driver_reactor.Started(@TypeOf(driver.internal).kind) {
    if (@TypeOf(driver.internal).kind == .hosted) return driver.start(pool, loop, resolver, null);
    try driver.start(pool, loop, resolver, null);
    driver.wake();
}

fn join(self: anytype, loop: anytype) driver_reactor.Started(@TypeOf(self.*).kind) {
    if (@TypeOf(self.*).kind == .hosted) return;
    self.poller = .init(@TypeOf(self.*), "poller", @TypeOf(self.*).on_poll);
    return self.part.join(loop, &self.poller);
}

/// The socket of one connection.
const Socket = struct {
    descriptor: ?rotor.Descriptor = null,
    /// The loop reads it until the connect ends.
    address: union { ip: rotor.Address, unix: rotor.UnixAddress } = undefined,
    /// Whether the loop has the close.
    is_closing: bool = false,
    /// Whether the close came before the end of a receive.
    is_closed: bool = false,
    receiving: shared_buffers.Receiving = .{},
};

fn user_data_of(tag: u32, id: trompa.OperationId) u64 {
    return @as(u64, tag) << constants.tag_shift | @as(u64, id.connection) << constants.connection_shift | @intFromEnum(id.kind);
}

/// The operation that an event is of, or null for one of another part.
fn id_of(tag: u32, event: rotor.Event) ?trompa.OperationId {
    // A message has what another loop wrote there.
    if (event.flags.message or event.user_data >> constants.tag_shift != tag) return null;
    const rest: u32 = @truncate(event.user_data);
    const kind = std.enums.fromInt(Kind, @as(u8, @truncate(rest))) orelse return null;
    return .{ .connection = std.math.cast(u8, rest >> constants.connection_shift) orelse return null, .kind = kind };
}

/// Gives an event to the resolver, which can have the addresses of a name now.
fn apply_to_resolver(self: anytype, event: rotor.Event, now: trompa.Now) bool {
    if (@TypeOf(self.*).Resolver == void) return false;
    const resolver = self.resolver orelse return false;
    if (!resolver.apply(event, now.monotonic_ns)) return false;
    take_names(self, now);
    return true;
}

fn limit_of(self: anytype) rotor.WaitLimit {
    // The task of a reactor has told the program of each event that waits.
    const deadline_ns = (if (@TypeOf(self.*).kind == .hosted) self.pool.deadline() else self.pool.turn_deadline()) orelse return .none;
    if (deadline_ns <= self.seen_ns) return .now;
    // The loop can run on another clock, so only the time that is left counts.
    return .at(self.seen_loop_ns +| (deadline_ns - self.seen_ns));
}

fn run_turn(self: anytype, now: trompa.Now) void {
    self.seen_ns = now.monotonic_ns;
    self.seen_loop_ns = self.loop.now_ns();
    const count = self.pool.turn(now, &self.operations);
    for (self.operations[0..count]) |*operation| start_operation(self, operation, now);
    submit_waiting(self);
}

fn run_attached(self: anytype, now: trompa.Now) void {
    const Internal = @TypeOf(self.*);
    var taken: u16 = 0;
    while (taken < limits.attached_events_per_run_max) : (taken += 1) {
        const event = self.part.take() orelse break;
        end_operation(self, id_of(Internal.tag, event).?, event, now);
    }
    if (Internal.Resolver != void and self.resolver != null) take_names(self, now);
    run_turn(self, now);
    if (self.part.count > 0) self.part.wake();
    // The task itself costs one unit, which pays for the first event.
    self.loop.charge_task(taken -| 1);
}

/// rotor calls it in each tick, before the wait. So it sees what a `take` of the program freed, and the place of an operation
/// that ended.
fn poll(self: anytype) rotor.WaitLimit {
    submit_waiting(self);
    const limit = limit_of(self);
    if (@intFromEnum(limit) > self.loop.now_ns()) return limit;
    // The task is in the queue now, so the tick does not wait.
    self.part.wake();
    return .none;
}

fn start_operation(self: anytype, operation: *const trompa.Operation, now: trompa.Now) void {
    const id = operation.id;
    const socket = &self.sockets[id.connection];
    switch (operation.kind) {
        .receive => |bytes| {
            assert(socket.receiving.wanted == null and bytes.len > 0);
            socket.receiving.wanted = bytes;
            const own: trompa.OperationId = .{ .connection = id.connection, .kind = .receive };
            if (!give(self, own, now) and socket.receiving.staying == null) start_receive(self, own);
        },
        .send => |bytes| {
            const own: trompa.OperationId = .{ .connection = id.connection, .kind = .send };
            if (send_now(socket.descriptor.?, bytes)) |count| return complete(self, own, .{ .sent = count }, now);
            submit(self, .send(user_data_of(@TypeOf(self.*).tag, own), socket.descriptor.?, bytes));
        },
        .resolve, .connect, .connect_unix, .close => start_rare(self, operation, now),
    }
}

/// Starts an operation that a connection has when it opens or ends.
noinline fn start_rare(self: anytype, operation: *const trompa.Operation, now: trompa.Now) void {
    const id = operation.id;
    const socket = &self.sockets[id.connection];
    const user_data = user_data_of(@TypeOf(self.*).tag, id);
    switch (operation.kind) {
        .receive, .send => unreachable,
        .resolve => |text| start_name(self, id, text, now),
        .connect => |*to| {
            assert(socket.descriptor == null);
            socket.address = .{ .ip = address_of(&to.address, to.port) };
            socket.descriptor = open(socket.address.ip.family) catch return complete(self, id, .failed, now);
            submit(self, .connect(user_data, socket.descriptor.?, &socket.address.ip));
        },
        .connect_unix => |*to| {
            assert(socket.descriptor == null);
            socket.address = .{ .unix = unix_address_of(to) };
            socket.descriptor = rotor.sync.open_unix_socket() catch return complete(self, id, .failed, now);
            submit(self, .connect_unix(user_data, socket.descriptor.?, &socket.address.unix));
        },
        .close => {
            // The pool closes a connection without a socket only while it waits for a name.
            const descriptor = socket.descriptor orelse return cancel_name(self, id, now);
            assert(!socket.is_closing);
            socket.is_closing = true;
            submit(self, .close(user_data, descriptor));
        },
    }
}

/// Starts a receive for a connection that has none in the loop.
fn start_receive(self: anytype, id: trompa.OperationId) void {
    const socket = &self.sockets[id.connection];
    const receiving = &socket.receiving;
    const user_data = user_data_of(@TypeOf(self.*).tag, id);
    if (receiving.has_short_answers() and self.shared.start(self.loop, &self.part, receiving, user_data, socket.descriptor.?)) return;
    submit(self, .receive(user_data, socket.descriptor.?, receiving.wanted.?));
}

/// Gives the pool what it wants from the shared buffers, or the end of the stream. False when neither is there.
fn give(self: anytype, id: trompa.OperationId, now: trompa.Now) bool {
    const receiving = &self.sockets[id.connection].receiving;
    const wanted = receiving.wanted orelse return false;
    const count = self.shared.take(self.loop, receiving, wanted);
    const result: trompa.Result = if (count > 0) .{ .received = count } else receiving.end orelse return false;
    receiving.wanted = null;
    complete(self, id, result, now);
    return true;
}

fn end_receive(self: anytype, id: trompa.OperationId, event: rotor.Event, now: trompa.Now) void {
    const socket = &self.sockets[id.connection];
    const receiving = &socket.receiving;
    if (receiving.staying == null) {
        const count: ?usize = if (event.outcome()) |found| found else |_| null;
        receiving.note(count);
        receiving.wanted = null;
        return complete(self, id, if (count) |bytes| .{ .received = bytes } else .failed, now);
    }
    self.shared.apply(self.loop, receiving, event);
    const has_given = give(self, id, now);
    if (receiving.staying != null) return;
    if (!has_given and receiving.wanted != null) {
        if (!socket.is_closing) return start_receive(self, id);
        receiving.wanted = null;
        complete(self, id, .failed, now);
    }
    if (socket.is_closed) end_socket(self, .{ .connection = id.connection, .kind = .close }, now);
}

fn end_socket(self: anytype, id: trompa.OperationId, now: trompa.Now) void {
    self.shared.drop(self.loop, &self.sockets[id.connection].receiving);
    self.sockets[id.connection] = .{};
    // The loop holds nothing of the driver once each connection has ended.
    for (&self.sockets) |*socket| {
        if (socket.descriptor != null) break;
    } else self.shared.release(self.loop);
    complete(self, id, .closed, now);
}

fn address_of(address: *const trompa.Address, port: u16) rotor.Address {
    return switch (address.family) {
        .ipv4 => .ipv4(address.bytes[0..rotor.Address.ipv4_bytes].*, port),
        .ipv6 => .ipv6(address.bytes, port, 0),
    };
}

comptime {
    assert(trompa.UnixSocket.path_bytes_max <= rotor.constants.unix_path_bytes_max);
}

/// The pool checked the length and the bytes of the path when it started.
fn unix_address_of(socket: *const trompa.UnixSocket) rotor.UnixAddress {
    var buffer: [trompa.UnixSocket.path_bytes_max]u8 = undefined;
    const path = socket.write_path(&buffer) catch unreachable;
    return rotor.UnixAddress.init(path) catch unreachable;
}

/// A new socket, which sends each piece at once: the pool writes whole messages.
fn open(family: rotor.Address.Family) !rotor.Descriptor {
    const descriptor = try rotor.sync.open_socket(family);
    errdefer rotor.sync.close_now(descriptor);
    try rotor.sync.set_no_delay(descriptor, true);
    return descriptor;
}

fn submit(self: anytype, operation: rotor.Operation) void {
    // The pool has one operation of each kind for a connection at most, so each has a place.
    self.waiting[self.waiting_count] = self.part.mark(operation);
    self.waiting_count += 1;
}

/// Gives the loop what waits. It takes fewer when it has no space, and the rest goes with a later `drive`.
fn submit_waiting(self: anytype) void {
    var taken: usize = 0;
    while (taken < self.waiting_count) {
        const end = @min(self.waiting_count, taken + rotor.constants.batch_max);
        const count = self.loop.submit(self.waiting[taken..end], &.{});
        if (count == 0) break;
        taken += count;
    }
    self.waiting_count -= taken;
    std.mem.copyForwards(rotor.Operation, self.waiting[0..self.waiting_count], self.waiting[taken..][0..self.waiting_count]);
}

fn end_operation(self: anytype, id: trompa.OperationId, event: rotor.Event, now: trompa.Now) void {
    if (id.kind == .receive) return end_receive(self, .{ .connection = id.connection, .kind = .receive }, event, now);
    end_other(self, id, event, now);
}

noinline fn end_other(self: anytype, id: trompa.OperationId, event: rotor.Event, now: trompa.Now) void {
    assert(event.is_final());
    const socket = &self.sockets[id.connection];
    const count: ?usize = if (event.outcome()) |found| found else |_| null;
    switch (id.kind) {
        // A resolve is no operation of the loop.
        .resolve, .receive => unreachable,
        .connect => {
            if (count != null) return complete(self, id, .connected, now);
            // The next address gets a new socket. A close that the loop has ends this one.
            if (!socket.is_closing) {
                rotor.sync.close_now(socket.descriptor.?);
                socket.descriptor = null;
            }
            complete(self, id, .failed, now);
        },
        .send => complete(self, id, if (count) |bytes| .{ .sent = bytes } else .failed, now),
        .close => {
            // The end of the receive that stays can come after the close.
            if (socket.receiving.staying != null) socket.is_closed = true else end_socket(self, id, now);
        },
    }
}

inline fn complete(self: anytype, id: trompa.OperationId, result: trompa.Result, now: trompa.Now) void {
    self.pool.complete(id, &result, now);
}

fn start_name(self: anytype, id: trompa.OperationId, text: []const u8, now: trompa.Now) void {
    if (@TypeOf(self.*).Resolver == void) unreachable;
    if (self.known) |known| if (known.find(text)) |addresses| return complete(self, id, .{ .resolved = addresses }, now);
    const is_waiting = names_module.start(self.resolver.?, &self.names[id.connection], text, now.monotonic_ns);
    if (!is_waiting) return complete(self, id, .failed, now);
    // The resolver can have the answer already.
    take_names(self, now);
}

/// Ends the questions of a connection that closes before it has an address.
fn cancel_name(self: anytype, id: trompa.OperationId, now: trompa.Now) void {
    if (@TypeOf(self.*).Resolver == void) unreachable;
    names_module.cancel(self.resolver.?, &self.names[id.connection], now.monotonic_ns);
    complete(self, .{ .connection = id.connection, .kind = .resolve }, .failed, now);
    complete(self, id, .closed, now);
    take_names(self, now);
}

/// Takes each result of the resolver, and gives the pool the names that are complete.
fn take_names(self: anytype, now: trompa.Now) void {
    while (self.resolver.?.take(now.monotonic_ns)) |result| {
        const index = names_module.keep(&self.names, result) orelse continue;
        var found: [limits.family_addresses_max]trompa.Address = undefined;
        const addresses = self.names[index].write_addresses(&found);
        const id: trompa.OperationId = .{ .connection = @intCast(index), .kind = .resolve };
        complete(self, id, if (addresses.len > 0) .{ .resolved = addresses } else .failed, now);
    }
}

test "an address keeps its family, its bytes and its port" {
    var address: trompa.Address = .{ .family = .ipv6, .bytes = undefined };
    for (&address.bytes, 1..) |*byte, value| byte.* = @intCast(value);
    const ipv6 = address_of(&address, 5432);
    try std.testing.expectEqual(.ipv6, ipv6.family);
    try std.testing.expectEqual(address.bytes, ipv6.bytes);
    try std.testing.expectEqual(5432, ipv6.port);
    address.family = .ipv4;
    const ipv4 = address_of(&address, 5433);
    try std.testing.expectEqual(.ipv4, ipv4.family);
    try std.testing.expectEqual([_]u8{ 1, 2, 3, 4 }, ipv4.bytes[0..4].*);
    try std.testing.expectEqual(5433, ipv4.port);
}

test {
    _ = names_module;
}
