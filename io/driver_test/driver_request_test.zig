//! Requests on real sockets, and what the driver does with the loop.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const fixtures = @import("fixtures.zig");
const Program = @import("program.zig").Program;
const testing = std.testing;

/// It is large, and one test runs at a time.
threadlocal var program: Program = undefined;

test "a request that is longer than a segment arrives whole" {
    try program.init(.{ .is_secure = true });
    const text = [_]u8{'t'} ** 39_000;
    const handle = try program.submit(fixtures.Insert, .{ .text = &text });
    const event = try program.next();
    try testing.expectEqual(handle, event.handle);
    try testing.expectEqual(trompa.Outcome.committed, event.kind.done.outcome);
    try testing.expectEqual(1, program.server.database.committed[fixtures.insert_place]);
    try program.deinit();
}

test "a deadline ends a request on time, and the server learns of the cancel" {
    try program.init(.{});
    try program.wait_for_connections(3);
    const start_ns = program.now().monotonic_ns;
    const wait_ns = fixtures.second_ns / 10;
    _ = try program.pool.submit(fixtures.SelectSlow, .{}, &.{ .deadline_ns = start_ns + wait_ns }, start_ns);
    const event = try program.next();
    const spent_ns = program.now().monotonic_ns - start_ns;
    try testing.expectEqual(trompa.Cause.deadline, event.kind.failed.cause);
    try testing.expect(spent_ns >= wait_ns and spent_ns < 2 * fixtures.second_ns);
    // The cancel goes over a connection of its own, and the pool keeps the three that it has.
    try program.wait_for_connections(3);
    try testing.expectEqual(4, program.server.connections);
    try program.deinit();
}

test "a commit is unknown when its server is gone, and the pool connects again" {
    try program.init(.{});
    try program.wait_for_connections(3);
    _ = try program.submit(fixtures.InsertStandby, .{});
    try program.wait_for_commit(fixtures.standby_place);
    try program.server.crash();
    const event = try program.next();
    try testing.expectEqual(trompa.Cause.connection, event.kind.failed.cause);
    try testing.expectEqual(trompa.Outcome.unknown, event.kind.failed.outcome);
    // The loop can bring the end of each connection on a tick of its own. A request on a connection whose end has
    // not come yet fails too, so the test waits for three new ones. The pool lets go of the event first.
    try testing.expectEqual(null, program.pool.take());
    try program.wait_for_accepted(6);
    try program.wait_for_connections(3);
    try program.expect_items(try program.submit(fixtures.Select, .{}));
    try program.deinit();
}

test "a socket sends each piece at once" {
    try program.init(.{});
    try program.wait_for_connections(3);
    for (program.driver.internal.sockets[0..3]) |*socket| {
        var is_set: c_int = 0;
        var is_set_bytes: std.posix.socklen_t = @sizeOf(c_int);
        try testing.expectEqual(0, std.posix.system.getsockopt(socket.descriptor.?, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&is_set), &is_set_bytes));
        try testing.expect(is_set != 0);
    }
    try program.deinit();
}

test "the driver takes its own events alone" {
    try program.init(.{});
    try program.wait_for_connections(3);
    const own: u64 = 0x7067 << 32;
    const others = [_]rotor.Event{
        // An operation of another part, a message of another loop, and numbers that no operation has.
        .success(1 << 32, 0),
        .success(0, 0),
        .message(own | 2, 0),
        .success(own | 5, 0),
        .success(own | 1 << 16, 0),
    };
    for (others) |event| try testing.expect(!program.driver.apply(event, program.now()));
    try program.deinit();
}
