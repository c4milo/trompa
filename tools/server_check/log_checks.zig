//! What a program can write to its log and its traces, against a real server (docs/design.md §4, "Logs and traces").
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const request_checks = @import("request_checks.zig");
const statements = @import("statements.zig");
const Check = request_checks.Check;
const Client = client_module.Client;
const EntryTag = @typeInfo(trompa.LogEntry.Kind).@"union".tag_type.?;
const testing = std.testing;

const sleep_seconds: f64 = 0.2;
const sleep_ns: u64 = 200 * std.time.ns_per_ms;
/// More entries than a check waits for.
const entries_max: usize = 100;

pub const checks = [_]Check{
    .{ .name = "a span has the process of the server and its time", .run = spans },
    .{ .name = "the log has each message of the server that is no error", .run = messages },
    .{ .name = "the log says why a session ended, and when the next one opened", .run = sessions },
};

/// The next entry of this kind. Those before it are dropped.
fn next_entry(client: *Client, tag: EntryTag) !trompa.LogEntry {
    for (0..entries_max) |_| {
        const entry = client.inner.take_log() orelse return error.NoEntry;
        if (entry.kind == tag) return entry;
    }
    return error.NoEntry;
}

fn spans(client: *Client) !void {
    const handle = try client.submit(statements.Backend, .{});
    const rows = switch ((try client.next()).kind) {
        .rows => |rows| rows,
        else => return error.NoRows,
    };
    const process_id: u32 = @intCast((try rows.next(statements.Backend)).?.value);
    const span = (try client.expect_done(handle, .committed)).span;
    try testing.expectEqual(process_id, span.process_id);
    try testing.expectEqual(1, span.rows);
    try testing.expectEqualStrings(statements.Backend.description.sql, span.sql);

    const before_ns = client.now_ns();
    const slow = (try client.expect_done(try client.submit(statements.Sleep, .{ .seconds = sleep_seconds }), .committed)).span;
    try testing.expect(slow.submitted_ns >= before_ns and slow.sent_ns.? >= slow.submitted_ns);
    try testing.expect(slow.answered_ns.? - slow.sent_ns.? >= sleep_ns);
    try testing.expect(slow.ended_ns >= slow.answered_ns.? and client.now_ns() >= slow.ended_ns);
}

fn messages(client: *Client) !void {
    try client.execute("DO $$ BEGIN RAISE NOTICE 'one %', 1; RAISE WARNING 'two'; END $$");
    const notice = try next_entry(client, .notice);
    try testing.expectEqual(.notice, notice.kind.notice);
    try testing.expectEqualStrings("one 1", notice.server.?.message());
    const warning = try next_entry(client, .notice);
    try testing.expectEqual(.warning, warning.kind.notice);
    try testing.expectEqualStrings("two", warning.server.?.message());
    try testing.expectEqual(.warn, warning.level());
}

fn sessions(client: *Client) !void {
    const end = try client.end_of(try client.submit_sql("SELECT pg_terminate_backend(pg_backend_pid())::text AS value"));
    // The span is valid until the pool gives the next event.
    const process_id = switch (end) {
        inline else => |final| final.span.process_id,
    };
    try client.wait_for_sessions();
    const ended = try next_entry(client, .ended);
    try testing.expectEqual(.server, ended.kind.ended.cause);
    try testing.expectEqual(.admin_shutdown, ended.server.?.sqlstate);
    try testing.expectEqual(process_id, ended.process_id);
    const opened = try next_entry(client, .opened);
    try testing.expectEqual(ended.connection, opened.connection);
    try testing.expect(opened.kind.opened.took_ns > 0 and opened.process_id.? != ended.process_id.?);
}
