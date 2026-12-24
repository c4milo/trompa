//! What each session of a pool starts with, at a server that runs (docs/design.md §4, "Settings of a session").
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const statements = @import("statements.zig");
const Client = client_module.Client;
const testing = std.testing;

/// `configure` gives each session a value of its own, and `run` finds them at the server.
pub fn configure(config: *trompa.Config) void {
    config.settings = &.{
        .{ .name = "search_path", .value = "shop, public" },
        .{ .name = "lock_timeout", .value = "2s" },
    };
    config.server_options = "-c geqo=off --work_mem=7MB";
    config.session_sql = "SET enable_mergejoin = off; SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL SERIALIZABLE";
}

pub fn run(client: *Client) !void {
    try client.wait_for_sessions();
    const expected = [_]struct { []const u8, []const u8 }{
        .{ "search_path", "shop, public" },
        .{ "lock_timeout", "2s" },
        .{ "geqo", "off" },
        .{ "work_mem", "7MB" },
        .{ "enable_mergejoin", "off" },
        .{ "default_transaction_isolation", "serializable" },
        // With no timeout in the configuration, the server has its own.
        .{ "statement_timeout", "0" },
    };
    for (expected) |setting| {
        const name, const value = setting;
        _ = try client.expect_done(try client.submit(statements.CheckSetting, .{ .name = name, .value = value }), .committed);
    }
    // A setting of the startup message is the default of the session.
    try client.execute("RESET lock_timeout");
    _ = try client.expect_done(try client.submit(statements.CheckSetting, .{ .name = "lock_timeout", .value = "2s" }), .committed);
}

/// The server does not start a session with these, and says why.
pub const Refused = enum { unknown_setting, bad_value, failing_sql, open_transaction };

pub fn configure_refused(config: *trompa.Config, refused: Refused) void {
    switch (refused) {
        .unknown_setting => config.settings = &.{.{ .name = "no_such_setting", .value = "1" }},
        .bad_value => config.settings = &.{.{ .name = "lock_timeout", .value = "soon" }},
        .failing_sql => config.session_sql = "SELECT 1; SELECT 1 / 0",
        .open_transaction => config.session_sql = "BEGIN",
    }
}

pub fn run_refused(client: *Client, refused: Refused) !void {
    const cause: trompa.ConnectCause, const sqlstate: ?*const [5]u8 = switch (refused) {
        .unknown_setting => .{ .server, "42704" },
        .bad_value => .{ .server, "22023" },
        .failing_sql => .{ .session_sql, "22012" },
        .open_transaction => .{ .session_sql, null },
    };
    const failure = try client.connect_failure();
    try testing.expectEqual(cause, failure.cause);
    const server = failure.server orelse return testing.expectEqual(null, sqlstate);
    try testing.expectEqualStrings(sqlstate.?, &server.sqlstate.to_text());
}
