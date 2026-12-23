//! trompa_rotor: runs a pool on a rotor loop (docs/design.md §4). It opens the sockets, starts each operation that
//! the pool asks for, and says how each one ended. It is the one part of trompa that opens a socket.
//!
//! The program owns the loop, and other parts of it can use the same one. In each round of its loop, the program:
//!
//! 1. calls `drive`, after its last call to the pool,
//! 2. gives `limit` to the loop's `wait_until`, and ticks,
//! 3. gives each event to `apply`, which returns false for an event of another part,
//! 4. takes the events of the pool.
//!
//! The build of the program gives this module its `rotor`, so that the program has one rotor.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const trompa = @import("trompa");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const names_module = @import("names.zig");
const Kind = @FieldType(trompa.OperationId, "kind");

comptime {
    // This runs the comptime block of `trompa`, which the C of stdx needs.
    _ = trompa;
}

pub const DriverOptions = struct {
    /// What finds the addresses of an endpoint that is a name, such as cocuyo's `cocuyo_rotor.Resolver(...)`. The
    /// driver needs `start`, `cancel`, `apply` and `take` of it.
    Resolver: type = void,
    /// The high half of the `user_data` of each operation. No other part of the program uses it on the same loop.
    tag: u32 = constants.tag_default,
};

/// What runs a pool of the type `Pool`. It does not move after `init`. It needs no end: the loop holds nothing of
/// it once the pool has `closed`.
pub fn Driver(comptime Pool: type, comptime options: DriverOptions) type {
    comptime assert(Pool.addresses_max == limits.family_addresses_max);
    return struct {
        const Self = @This();
        const Resolver = options.Resolver;
        const tag = options.tag;

        /// The most operations that the driver has in the loop. `Loop.Options.operations` has room for them, and
        /// for those of the resolver and of the program. In a loop with less room, an operation waits.
        pub const loop_operations: u32 = Pool.operations_max;

        pool: *Pool,
        loop: *rotor.Loop,
        resolver: ?*Resolver,
        operations: [Pool.operations_max]trompa.Operation,
        sockets: [Pool.sockets_max]Socket,
        names: [Pool.sockets_max]names_module.Name(names_module.HandleOf(Resolver)),
        /// What the loop has not taken yet, in order.
        waiting: [Pool.operations_max]rotor.Operation,
        waiting_count: usize,
        /// Whether the pool has heard of an end since its last turn, so that it can have more work now.
        is_turn_due: bool,
        /// The time of the last `drive`, on the program's clock and on the loop's.
        seen_ns: u64,
        seen_loop_ns: u64,

        /// Fails when an endpoint is a name.
        pub fn init(self: *Self, pool: *Pool, loop: *rotor.Loop) error{NameNeedsResolver}!void {
            if (pool.has_names()) return error.NameNeedsResolver;
            self.reset(pool, loop, null);
        }

        /// The resolver runs on the same loop, and it serves this driver alone. The program still starts and ends
        /// it. It needs room for two questions for each connection.
        pub fn init_with_resolver(self: *Self, pool: *Pool, loop: *rotor.Loop, resolver: *Resolver) void {
            comptime if (Resolver == void) @compileError("trompa: `DriverOptions.Resolver` names the type of the resolver");
            self.reset(pool, loop, resolver);
        }

        fn reset(self: *Self, pool: *Pool, loop: *rotor.Loop, resolver: ?*Resolver) void {
            self.pool = pool;
            self.loop = loop;
            self.resolver = resolver;
            self.sockets = @splat(.{});
            self.names = @splat(.{});
            self.waiting_count = 0;
            self.is_turn_due = false;
            self.seen_ns = 0;
            self.seen_loop_ns = 0;
        }

        /// Starts what the pool needs now.
        pub fn drive(self: *Self, now: trompa.Now) void {
            run_turn(self, now);
        }

        /// Takes one event of the loop. False when it belongs to another part of the program.
        pub fn apply(self: *Self, event: rotor.Event, now: trompa.Now) bool {
            const id = id_of(tag, event) orelse return apply_to_resolver(self, event, now);
            end_operation(self, id, event, now);
            return true;
        }

        /// How long the loop can wait, when nothing ends before.
        pub fn limit(self: *const Self) rotor.WaitLimit {
            return limit_of(self);
        }

        fn user_data(id: trompa.OperationId) u64 {
            return user_data_of(tag, id);
        }
    };
}

/// The socket of one connection.
const Socket = struct {
    descriptor: ?rotor.Descriptor = null,
    /// The loop reads it until the connect ends.
    address: rotor.Address = undefined,
    /// Whether the loop has the close.
    is_closing: bool = false,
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
    if (self.is_turn_due) return .now;
    const deadline_ns = self.pool.deadline() orelse return .none;
    if (deadline_ns <= self.seen_ns) return .now;
    // The loop can run on another clock, so only the time that is left counts.
    return .at(self.seen_loop_ns +| (deadline_ns - self.seen_ns));
}

fn run_turn(self: anytype, now: trompa.Now) void {
    self.is_turn_due = false;
    self.seen_ns = now.monotonic_ns;
    self.seen_loop_ns = self.loop.now_ns();
    const count = self.pool.turn(now, &self.operations);
    for (self.operations[0..count]) |*operation| start(self, operation, now);
    submit_waiting(self);
}

fn start(self: anytype, operation: *const trompa.Operation, now: trompa.Now) void {
    const id = operation.id;
    const socket = &self.sockets[id.connection];
    const user_data = @TypeOf(self.*).user_data(id);
    switch (operation.kind) {
        .resolve => |text| start_name(self, id, text, now),
        .connect => |*to| {
            assert(socket.descriptor == null);
            socket.address = address_of(&to.address, to.port);
            socket.descriptor = open(socket.address.family) catch return complete(self, id, .failed, now);
            submit(self, .connect(user_data, socket.descriptor.?, &socket.address));
        },
        .receive => |bytes| submit(self, .receive(user_data, socket.descriptor.?, bytes)),
        .send => |bytes| submit(self, .send(user_data, socket.descriptor.?, bytes)),
        .close => {
            // The pool closes a connection without a socket only while it waits for a name.
            const descriptor = socket.descriptor orelse return cancel_name(self, id, now);
            assert(!socket.is_closing);
            socket.is_closing = true;
            submit(self, .close(user_data, descriptor));
        },
    }
}

fn address_of(address: *const trompa.Address, port: u16) rotor.Address {
    return switch (address.family) {
        .ipv4 => .ipv4(address.bytes[0..rotor.Address.ipv4_bytes].*, port),
        .ipv6 => .ipv6(address.bytes, port, 0),
    };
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
    self.waiting[self.waiting_count] = operation;
    self.waiting_count += 1;
}

/// Gives the loop what waits. It takes fewer when it has no room, and the rest goes with a later `drive`.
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
    assert(event.is_final());
    const socket = &self.sockets[id.connection];
    const count: ?usize = if (event.outcome()) |found| found else |_| null;
    switch (id.kind) {
        // A resolve is no operation of the loop.
        .resolve => unreachable,
        .connect => {
            if (count != null) return complete(self, id, .connected, now);
            // The next address gets a new socket. A close that the loop has ends this one.
            if (!socket.is_closing) {
                rotor.sync.close_now(socket.descriptor.?);
                socket.descriptor = null;
            }
            complete(self, id, .failed, now);
        },
        .receive => complete(self, id, if (count) |bytes| .{ .received = bytes } else .failed, now),
        .send => complete(self, id, if (count) |bytes| .{ .sent = bytes } else .failed, now),
        .close => {
            socket.* = .{};
            complete(self, id, .closed, now);
        },
    }
}

fn complete(self: anytype, id: trompa.OperationId, result: trompa.Result, now: trompa.Now) void {
    self.pool.complete(id, &result, now);
    self.is_turn_due = true;
}

fn start_name(self: anytype, id: trompa.OperationId, text: []const u8, now: trompa.Now) void {
    if (@TypeOf(self.*).Resolver == void) unreachable;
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
