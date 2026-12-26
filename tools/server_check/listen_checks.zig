//! What a program learns of its channels, against a real server (docs/design.md §4, "LISTEN and NOTIFY").
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const request_checks = @import("request_checks.zig");
const statements = @import("statements.zig");
const Check = request_checks.Check;
const Client = client_module.Client;
const Handle = trompa.Handle;
const testing = std.testing;

const channel = "Jobs \"new\"";
const other_channel = "other";
/// The longest name, when each byte of it is two in SQL.
const longest_channel = "\"" ** 63;
const longest_payload_bytes = 7999;
/// More events than a check has.
const events_max: usize = 100;
/// The server sends a notification in this time, when there is one.
const quiet_ns: u64 = 300 * std.time.ns_per_ms;
const options = client_module.options;

pub const checks = [_]Check{
    .{ .name = "a program receives a NOTIFY once its transaction commits", .run = transactions },
    .{ .name = "a program receives each channel by its exact name", .run = channels },
    .{ .name = "a payload has a longest length", .run = payloads },
    .{ .name = "a new session listens again", .run = lost_session },
    .{ .name = "a program that stops a channel receives it no more", .run = stopped },
};

fn listen(client: *Client, name: []const u8) !Handle {
    const handle = try client.inner.listen(name, .{});
    try expect_listening(client, handle);
    return handle;
}

fn expect_listening(client: *Client, handle: Handle) !void {
    const event = try client.next();
    if (event.handle != handle or event.kind != .listening) return error.NotListening;
}

/// The request commits, and the program receives the payload once. Either can come first.
fn expect_notification(client: *Client, listener: Handle, request: Handle, name: []const u8, payload: []const u8) !void {
    var has_ended = false;
    var has_notification = false;
    for (0..events_max) |_| {
        if (has_ended and has_notification) return;
        const event = try client.next();
        switch (event.kind) {
            .rows => {},
            .done => has_ended = event.handle == request,
            .notification => |notification| {
                try testing.expect(event.handle == listener and !has_notification and notification.process_id > 0);
                try testing.expectEqualStrings(name, notification.channel);
                try testing.expectEqualStrings(payload, notification.payload);
                has_notification = true;
            },
            .failed => |failure| {
                _ = try client_module.check_done(.{ .failed = failure }, .committed);
            },
            .copy_writable, .copy_data, .listening, .credential_wanted, .replicating, .slot_made, .change => return error.UnexpectedEvent,
        }
    }
    return error.Stuck;
}

fn stop(client: *Client, handle: Handle) !void {
    try testing.expect(client.inner.cancel(handle));
    _ = try client.expect_failure(handle, .canceled, .not_committed);
}

fn transactions(client: *Client) !void {
    const listener = try listen(client, channel);
    const notify: trompa.Notify.Parameters = .{ .channel = channel, .payload = "one" };
    const first = try client.inner.begin(.{});
    for (0..2) |_| _ = try client.expect_done(try client.inner.submit_in(first, trompa.Notify, notify, options), .in_transaction);
    try client.wait(quiet_ns);
    try expect_notification(client, listener, try client.inner.commit(first, options), channel, notify.payload);
    const second = try client.inner.begin(.{});
    _ = try client.expect_done(try client.inner.submit_in(second, trompa.Notify, notify, options), .in_transaction);
    _ = try client.expect_done(try client.inner.rollback(second, options), .not_committed);
    try client.wait(quiet_ns);
    const batch = try client.inner.submit_batch(.{ .{ statements.InsertItem, .{ .id = 300 } }, .{ trompa.Notify, .{ .channel = channel } } }, options);
    try expect_notification(client, listener, batch, channel, "");
    try stop(client, listener);
}

fn channels(client: *Client) !void {
    const listeners = [_]Handle{ try listen(client, channel), try listen(client, longest_channel), try listen(client, other_channel) };
    for ([_][]const u8{ channel, longest_channel, other_channel }, listeners) |name, listener| {
        try expect_notification(client, listener, try client.submit(trompa.Notify, .{ .channel = name, .payload = name }), name, name);
    }
    // No quotes, so the name has small letters.
    try client.execute("NOTIFY OTHER2");
    const small = try listen(client, "other2");
    try expect_notification(client, small, try client.submit_sql("NOTIFY OTHER2, 'small'"), "other2", "small");
    try stop(client, small);
    for (listeners) |listener| try stop(client, listener);
}

fn payloads(client: *Client) !void {
    const listener = try listen(client, other_channel);
    const longest: [longest_payload_bytes]u8 = @splat('x');
    try expect_notification(client, listener, try client.submit_sql("SELECT pg_notify('other', repeat('x', 7999))"), other_channel, &longest);
    _ = try client.expect_server_error(try client.submit_sql("SELECT pg_notify('other', repeat('x', 8000))"), .invalid_parameter_value);
    try stop(client, listener);
}

/// The server ends the session that listens, and the next one receives each channel.
fn lost_session(client: *Client) !void {
    const listeners = [_]Handle{ try listen(client, channel), try listen(client, other_channel) };
    const ended = try client.read(statements.EndListener, .{});
    try testing.expectEqual(1, ended);
    var is_listening = [_]bool{ false, false };
    for (listeners) |_| {
        const event = try client.next();
        const place = std.mem.indexOfScalar(Handle, &listeners, event.handle) orelse return error.OtherRequest;
        try testing.expect(event.kind == .listening and !is_listening[place]);
        is_listening[place] = true;
    }
    try expect_notification(client, listeners[0], try client.submit(trompa.Notify, .{ .channel = channel, .payload = "two" }), channel, "two");
    for (listeners) |listener| try stop(client, listener);
}

fn stopped(client: *Client) !void {
    const listener = try listen(client, channel);
    try testing.expectError(error.AlreadyListening, client.inner.listen(channel, .{}));
    try stop(client, listener);
    _ = try client.expect_done(try client.submit(trompa.Notify, .{ .channel = channel }), .committed);
    try client.wait(quiet_ns);
    try stop(client, try listen(client, channel));
}
