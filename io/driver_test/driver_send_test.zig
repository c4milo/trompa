//! How the driver sends, over a pool that asks for what a test says. The other end of the connection is a socket of the test.
const std = @import("std");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const Link = @import("link.zig").Link;
const testing = std.testing;

/// What the driver sends, again and again.
const stream = &constants.long_answer;

/// Takes all that is at the other end now, and compares it with the stream.
fn read_whole(link: *Link, seen_bytes: *usize) !void {
    var bytes: [limits.link_bytes_max]u8 = undefined;
    for (0..limits.stream_parts_max) |_| {
        const count = try link.read(&bytes);
        if (count == 0) return;
        for (bytes[0..count], seen_bytes.*..) |byte, place| try testing.expectEqual(stream[place % stream.len], byte);
        seen_bytes.* += count;
    }
    return error.Stuck;
}

/// Asks for the send of the next part of the stream, and adds what it took at once.
fn send_part(link: *Link, sent_bytes: *usize) void {
    link.pool.sent = null;
    link.ask(.send, .{ .send = stream[sent_bytes.* % stream.len ..] });
    sent_bytes.* += link.pool.sent orelse 0;
}

test "a send that the socket takes ends at once, and the loop has no part in it" {
    var link: Link = undefined;
    try link.init();
    try testing.expectEqual(0, link.loop.in_flight());
    link.ask(.send, .{ .send = "four" });
    try testing.expectEqual(4, link.pool.sent);
    try testing.expectEqual(0, link.loop.in_flight());
    var bytes: [limits.link_bytes_max]u8 = undefined;
    for (0..limits.ticks_max) |_| {
        const count = try link.read(&bytes);
        if (count == 0) continue;
        try testing.expectEqualStrings("four", bytes[0..count]);
        break;
    } else return error.Stuck;
    try link.deinit();
}

test "a send waits in the loop while the socket is full, and each byte comes once and in order" {
    var link: Link = undefined;
    try link.init();
    var sent_bytes: usize = 0;
    var seen_bytes: usize = 0;
    // The other end takes nothing, so the socket is full after some parts. The driver goes on without a wait.
    for (0..limits.stream_parts_max) |_| {
        send_part(&link, &sent_bytes);
        if (link.pool.sent == null) break;
    } else return error.Stuck;
    try testing.expectEqual(1, link.loop.in_flight());
    for (0..limits.stream_parts_max) |_| {
        try read_whole(&link, &seen_bytes);
        try link.tick();
        sent_bytes += link.pool.sent orelse continue;
        break;
    } else return error.Stuck;
    for (0..limits.stream_parts_max) |_| {
        if (seen_bytes == sent_bytes) break;
        try read_whole(&link, &seen_bytes);
    } else return error.Stuck;
    try testing.expectEqual(0, link.loop.in_flight());
    try link.deinit();
}
