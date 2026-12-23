//! The gate of docs/design.md §14 step 5: a stream that is cut at any byte changes nothing, and one that ends
//! at any byte makes no request say something false.
const std = @import("std");
const testing = std.testing;
const link_module = @import("connection_link.zig");
const fixtures = @import("fixtures.zig");
const Link = link_module.Link;
const Options = link_module.Options;
const Scenario = fixtures.Scenario;

const Direction = enum { to_server, to_client };

/// Two runs come to the same results.
fn expect_same(expected: *const Link, actual: *const Link) !void {
    try testing.expectEqual(expected.ended, actual.ended);
    try testing.expectEqual(expected.closed, actual.closed);
    try testing.expectEqualSlices(link_module.Result, expected.results[0..expected.ended], actual.results[0..actual.ended]);
    try testing.expectEqual(expected.database.committed, actual.database.committed);
}

fn expect_every_byte(scenario: *const Scenario, comptime direction: Direction, is_pipelined: bool) !void {
    var whole: Link = undefined;
    var link: Link = undefined;
    const options: Options = .{ .is_pipelined = is_pipelined };
    try whole.run(scenario, &options);
    const bytes = @field(whole.options, @tagName(direction)).delivered;
    for (0..bytes) |at| {
        errdefer std.debug.print("{s}, {t}, at the byte {d}\n", .{ scenario.name, direction, at });
        var cut = options;
        @field(cut, @tagName(direction)).cut_at = at;
        try link.run(scenario, &cut);
        try expect_same(&whole, &link);
        var ended = options;
        @field(ended, @tagName(direction)).end_at = at;
        try link.run(scenario, &ended);
        try link.check_claims();
    }
}

test "a stream from the server is cut and ended at each byte" {
    for (&fixtures.scenarios) |*scenario| {
        inline for (.{ false, true }) |is_pipelined| try expect_every_byte(scenario, .to_client, is_pipelined);
    }
}

test "a stream to the server is cut and ended at each byte" {
    for (&fixtures.scenarios) |*scenario| {
        inline for (.{ false, true }) |is_pipelined| try expect_every_byte(scenario, .to_server, is_pipelined);
    }
}

fn expect_ends_after_change(scenario: *const Scenario, change: Options.Change) !void {
    errdefer std.debug.print("{s}, at the byte {d}\n", .{ scenario.name, change.at });
    var link: Link = undefined;
    link.run(scenario, &.{ .changes = &.{change} }) catch |err| {
        // A length that grew makes the connection wait for bytes that never come.
        return if (err == error.Stuck) {} else err;
    };
    if (link.closed != null) try testing.expectEqual(link.submitted, link.ended);
}

test "a byte that changes on its way makes no request end twice, and none stay open" {
    var whole: Link = undefined;
    for (&fixtures.scenarios) |*scenario| {
        try whole.run(scenario, &.{});
        for (0..whole.options.to_client.delivered) |at| {
            for ([_]u8{ 0x01, 0x80, 0xff }) |with| try expect_ends_after_change(scenario, .{ .at = at, .with = with });
        }
    }
}
