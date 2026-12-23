//! What a connection says of a notice, which the server can send between any two messages (docs/design.md §4, "Logs and
//! traces").
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const link_module = @import("connection_link.zig");
const wire = @import("wire");
const Link = link_module.Link;
const Options = link_module.Options;

const scenario: fixtures.Scenario = .{
    .name = "a statement with rows",
    .requests = &.{fixtures.alone(&.{fixtures.declared(.select_items)})},
    .expected = &.{},
};
const options: Options = .{ .hears_notices = true, .server = .{ .interruption = wire.fixtures.notice_response } };

test "a connection gives each notice, and a program that asked for none gets none" {
    var link: Link = undefined;
    try link.run(&scenario, &options);
    // One comes before each message of the server.
    try testing.expect(link.notices > 10);
    try testing.expectEqual(null, link.results[0].cause);
    try testing.expectEqual(.warning, link.results[0].warning);
    var deaf = options;
    deaf.hears_notices = false;
    var other: Link = undefined;
    try other.run(&scenario, &deaf);
    try testing.expectEqual(0, other.notices);
    try testing.expectEqualDeep(link.results[0], other.results[0]);
}

test "a stream with notices is cut and ended at each byte" {
    var whole: Link = undefined;
    var link: Link = undefined;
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
        try testing.expect(link.notices <= whole.notices);
    }
}

test "a notice has the server's own words, also before the login" {
    var input: [limits.login_input_bytes_max]u8 = undefined;
    var output: [limits.output_bytes_max]u8 = undefined;
    var client: connection.Connection = .init(&.{ .input = &input, .output = &output, .statements = &.{}, .hears_notices = true });
    try client.open(&.{ .security = .cleartext, .login = .trust, .user = "app" });
    const bytes = wire.fixtures.notice_response;
    @memcpy(client.receive_buffer()[0..bytes.len], bytes);
    client.received(bytes.len);
    const notice = &client.next().?.notice;
    try testing.expectEqual(connection.Severity.warning, notice.severity);
    try testing.expectEqual(.warning, notice.state);
    try testing.expectEqualStrings("a warning", notice.message);
    try testing.expectEqualStrings("a detail", notice.detail.?);
    try testing.expectEqual(null, client.next());
    try testing.expect(client.receive_buffer().len > 0);
}
