//! How the driver receives, over a pool that asks for what a test says. The other end of the connection is a socket of the test.
const std = @import("std");
const rotor = @import("rotor");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const link_module = @import("link.zig");
const Link = link_module.Link;
const testing = std.testing;

test "a connection with short answers leaves one receive in the loop" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    const first = link.staying();
    // More answers than there are buffers, so each buffer goes back. All of them come from one receive.
    for (0..constants.shared_buffers + 1) |_| try link.expect_answer("three");
    try testing.expectEqual(first, link.staying());
    // Bytes can come before the pool asks for them. A receive that has less space than there are bytes leaves the rest.
    try link.send_whole("four");
    try link.wait_for_kept();
    try testing.expectEqualStrings("fo", (try link.receive(2)).?);
    try testing.expectEqualStrings("ur", (try link.receive(link.bytes.len)).?);
    try testing.expectEqual(first, link.staying());
    try link.deinit();
}

test "a long answer comes whole and in order, and then each receive is one of its own" {
    var link: Link = undefined;
    try link.init();
    // The first bytes come from the shared buffers, more than all of them hold. The rest comes in the pool's own.
    for (0..constants.answers_long) |_| {
        try link.make_short();
        var sent: usize = 0;
        var received: usize = 0;
        for (0..limits.ticks_max) |_| {
            if (sent < constants.long_answer.len) sent += try link.send(constants.long_answer[sent..]);
            const bytes = (try link.receive(link.bytes.len)).?;
            try testing.expectEqualSlices(u8, constants.long_answer[received..][0..bytes.len], bytes);
            received += bytes.len;
            if (received == constants.long_answer.len) break;
        }
        try testing.expectEqual(constants.long_answer.len, received);
        // The receive that stayed can end after its last bytes.
        for (0..constants.quiet_ticks) |_| try link.tick();
        try testing.expectEqual(null, link.staying());
    }
    try link.deinit();
}

test "a long answer that comes by itself starts the count of the short ones again" {
    var link: Link = undefined;
    try link.init();
    for (1..constants.answers_before_shared) |_| try link.expect_answer("one");
    try link.expect_answer(constants.long_answer[0..constants.shared_buffer_bytes]);
    try link.make_short();
    try link.deinit();
}

test "a long answer ends the short ones, also when the loop has ended the receive" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    const staying = link.staying().?;
    const text = constants.long_answer[0..constants.shared_buffer_bytes];
    try link.send_whole(text);
    var events: [limits.events_per_tick_max]rotor.Event = undefined;
    for (0..limits.ticks_max) |_| {
        if (try link.loop.tick(&events, limits.tick_ns_max) > 0) break;
    } else return error.Stuck;
    // The kernel can end such a receive with each answer. Here the test says so, and ends it.
    events[0].flags.more = false;
    try testing.expect(link.driver.apply(events[0], link_module.now));
    link.loop.cancel(staying);
    while (link.loop.in_flight() > 0) _ = try link.loop.tick(&events, limits.tick_ns_max);
    try testing.expectEqualStrings(text, (try link.receive(link.bytes.len)).?);
    try link.make_short();
    try link.deinit();
}

test "a connection that is behind does not take the buffers of the others" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    for ([_][]const u8{ "first", "second" }) |text| {
        try link.send_whole(text);
        // Each text comes in an event of its own.
        for (0..constants.quiet_ticks) |_| try link.tick();
    }
    try testing.expectEqual(null, link.staying());
    try testing.expectEqualStrings("firstsecond", (try link.receive(link.bytes.len)).?);
    try link.make_short();
    try link.deinit();
}

/// The end of a stream while the receive stays: no bytes, or null for one that breaks.
fn expect_end(link: *Link, is_broken: bool) !void {
    const end = try link.receive(link.bytes.len);
    if (is_broken) try testing.expectEqual(null, end) else try testing.expectEqual(0, end.?.len);
    try testing.expectEqual(null, link.staying());
}

test "a stream ends or breaks while the receive stays" {
    for ([_]bool{ false, true }) |is_broken| {
        var link: Link = undefined;
        try link.init();
        try link.make_short();
        try link.close_peer(is_broken);
        try expect_end(&link, is_broken);
        try link.deinit();
    }
}

test "the bytes that came before the end of the stream come first" {
    for ([_]bool{ false, true }) |is_broken| {
        var link: Link = undefined;
        try link.init();
        try link.make_short();
        try link.send_whole("last");
        try link.wait_for_kept();
        try link.close_peer(is_broken);
        for (0..constants.quiet_ticks) |_| try link.tick();
        try testing.expectEqualStrings("last", (try link.receive(link.bytes.len)).?);
        try expect_end(&link, is_broken);
        try link.deinit();
    }
}

test "a connection closes while its receive stays" {
    for ([_]bool{ false, true }) |is_wanted| {
        // The end of the receive can come after the end of the close.
        for ([_]bool{ false, true }) |is_backward| {
            var link: Link = undefined;
            try link.init();
            try link.make_short();
            if (is_wanted) link.ask(.receive, .{ .receive = &link.bytes }) else try leave_bytes(&link);
            link.ask(.close, .close);
            try finish_in_order(&link, is_backward);
            try testing.expectEqual(@intFromBool(is_wanted), link.pool.failed);
            try testing.expectEqual(1, link.pool.closed_count);
            try link.end();
        }
    }
}

/// The buffer with these bytes goes back at the close.
fn leave_bytes(link: *Link) !void {
    try link.send_whole("left");
    try link.wait_for_kept();
}

/// Runs until the loop has nothing, and gives the driver the events then.
fn finish_in_order(link: *Link, is_backward: bool) !void {
    var events: [limits.events_per_tick_max]rotor.Event = undefined;
    var count: usize = 0;
    for (0..limits.ticks_max) |_| {
        if (link.loop.in_flight() == 0) break;
        count += try link.loop.tick(events[count..], limits.tick_ns_max);
    }
    if (is_backward) std.mem.reverse(rotor.Event, events[0..count]);
    for (events[0..count]) |event| try testing.expect(link.driver.apply(event, link_module.now));
}

test "a loop that has no buffers for the driver gives each answer its own receive" {
    var link: Link = undefined;
    try link.init();
    const first = try link.loop.reserve_buffer_group();
    for (1..rotor.constants.buffer_groups_max) |_| _ = try link.loop.reserve_buffer_group();
    for (0..constants.shared_buffers) |_| try link.expect_answer("one");
    try testing.expectEqual(null, link.staying());
    // It asks once.
    link.driver.internal.shared.group = first;
    try link.expect_answer("one");
    try testing.expectEqual(null, link.staying());
    try link.deinit();
}

test "a receive that is to stay waits in the driver while the loop is full, as each other one" {
    var link: Link = undefined;
    try link.init();
    for (0..constants.answers_before_shared) |_| try link.expect_answer("one");
    var timers: [limits.link_operations_max]rotor.Handle = undefined;
    for (&timers) |*timer| try testing.expectEqual(1, link.loop.submit(&.{.timer(0, constants.request_ns, 0)}, timer[0..1]));
    link.pool.received = null;
    link.ask(.receive, .{ .receive = &link.bytes });
    try testing.expectEqual(null, link.staying());
    for (timers) |timer| link.loop.cancel(timer);
    try link.send_whole("late");
    for (0..limits.ticks_max) |_| {
        if (link.pool.received != null) break;
        try link.tick();
    }
    try testing.expectEqual("late".len, link.pool.received);
    try link.deinit();
}

test "a connection receives by itself while the others have each shared buffer" {
    var link: Link = undefined;
    try link.init();
    try link.make_short();
    try link.take_buffers();
    try link.expect_answer("three");
    try testing.expectEqual(null, link.staying());
    try link.deinit();
}
