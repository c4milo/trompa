//! What a connection says of a NOTIFY on a channel that its session listens to (docs/design.md §4, "LISTEN and NOTIFY").
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const wire = @import("wire");
const fixtures = @import("fixtures.zig");
const link_module = @import("connection_link.zig");
const limits = @import("limits.zig");
const Link = link_module.Link;
const Options = link_module.Options;
const Scenario = fixtures.Scenario;
const script = fixtures.script;

const listen = script("LISTEN \"changes\"");
const unlisten = script("UNLISTEN \"changes\"");

/// The NOTIFY of a transaction comes once for each text, at the commit. The one that rolls back never comes.
const scenario: Scenario = .{
    .name = "a session that listens, and that notifies itself",
    .requests = &.{
        listen,
        script(fixtures.notify),
        fixtures.alone(&.{fixtures.declared(.select_items)}),
        script("BEGIN; " ++ fixtures.notify ++ "; INSERT e; " ++ fixtures.notify ++ "; COMMIT"),
        script("BEGIN; " ++ fixtures.notify ++ "; ROLLBACK"),
        script("BEGIN; LISTEN other; UNLISTEN \"changes\"; ROLLBACK; " ++ fixtures.notify),
        unlisten,
        script(fixtures.notify),
    },
    .expected = &.{},
};
const received_count: usize = 3;

test "a session receives each NOTIFY that commits while it listens" {
    var link: Link = undefined;
    try link.run(&scenario, &.{ .hears_notifications = true });
    try testing.expectEqual(received_count, link.notifications);
    try testing.expectEqual(scenario.requests.len, link.ended);
    for (link.results[0..link.ended]) |*result| try testing.expectEqual(null, result.cause);
    try link.run(&scenario, &.{});
    try testing.expectEqual(0, link.notifications);
}

test "a stream with notifications is cut and ended at each byte" {
    var whole: Link = undefined;
    var link: Link = undefined;
    const options: Options = .{ .hears_notifications = true };
    try whole.run(&scenario, &options);
    for (0..whole.options.to_client.delivered) |at| {
        var cut = options;
        cut.to_client.cut_at = at;
        try link.run(&scenario, &cut);
        try link_module.expect_same(&whole, &link);
        var ended = options;
        ended.to_client.end_at = at;
        try link.run(&scenario, &ended);
        try link.check_claims();
        try testing.expect(link.notifications <= received_count);
    }
}

test "a connection that runs nothing receives from another session at once" {
    const only: Scenario = .{ .name = "a session that listens", .requests = &.{listen}, .expected = &.{} };
    var link: Link = undefined;
    try link.run_requests(&only, &.{ .hears_notifications = true });
    for (1..limits.changes_max) |count| {
        const notification = &fixtures.notification;
        link.database.notify("other", notification.payload, notification.process_id);
        link.database.notify(notification.channel, notification.payload, notification.process_id);
        try testing.expect(link.connection.is_idle() and link.server.deadline() != null);
        link.server.turn(link.now_ns);
        try testing.expect(link.move_to_client());
        try testing.expect(try link.take_events());
        try testing.expectEqual(count, link.notifications);
        try testing.expectEqual(null, link.server.deadline());
        try testing.expect(link.connection.is_idle());
    }
}

test "a session learns nothing before it starts" {
    const only: Scenario = .{ .name = "a server that notifies between its messages", .requests = &.{listen}, .expected = &.{} };
    const notification = &fixtures.notification;
    var buffer: [limits.output_bytes_max]u8 = undefined;
    var writer: core.Writer = .init(&buffer);
    try sim.server_message.notification_response(&writer, notification.process_id, notification.channel, notification.payload);
    var link: Link = undefined;
    try link.run(&only, &.{ .hears_notifications = true, .server = .{ .interruption = writer.written() } });
    try testing.expect(link.notifications > 0);
    try testing.expectEqual(null, link.results[0].cause);
}

test "a notification before the login breaks the protocol" {
    var input: [limits.login_input_bytes_max]u8 = undefined;
    var output: [limits.output_bytes_max]u8 = undefined;
    var client: connection.Connection = .init(&.{ .input = &input, .output = &output, .statements = &.{}, .hears_notifications = true });
    try client.open(&.{ .security = .cleartext, .login = .trust, .user = "app" });
    const bytes = wire.fixtures.notification_response;
    @memcpy(client.receive_buffer()[0..bytes.len], bytes);
    client.received(bytes.len);
    try testing.expectEqual(.protocol, client.next().?.closed.cause);
}
