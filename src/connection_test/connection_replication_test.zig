//! A replication on a connection, against the simulated server (docs/design.md §4, "Logical replication"). A connection
//! that is lost at any byte loses no change.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const fixtures = @import("replication_fixtures.zig");
const limits = @import("limits.zig");
const Link = @import("replication_link.zig").Link;
const Options = @import("replication_link.zig").Options;
const Log = sim.replication_log.Log;
const LogChange = sim.replication_log.LogChange;
const LogTable = sim.replication_log.LogTable;
const LogValue = sim.replication_log.LogValue;

fn run(link: *Link, options: *const Options) !void {
    link.init(options);
    try link.run();
    try link.check();
}

/// Runs what `link` has, and the replication then ends for `cause`.
fn expect_refused(link: *Link, cause: core.Cause, table: ?[]const u8) !void {
    try expect_ended(link, if (cause == .server) .server else .unusable, cause, table);
}

/// The same, with what the connection says of its own end.
fn expect_ended(link: *Link, closed: connection.CloseCause, cause: core.Cause, table: ?[]const u8) !void {
    try link.run();
    try testing.expectEqual(closed, link.closed);
    try testing.expectEqual(null, link.server.violation);
    const refusal = link.replication.refusal orelse return error.NotRefused;
    try testing.expectEqual(cause, refusal.cause);
    try testing.expectEqual(table == null, refusal.table == null);
    if (table) |name| try testing.expectEqualStrings(name, refusal.table.?);
}

test "a program gets each change once, and the server can drop its whole log" {
    var link: Link = undefined;
    try run(&link, &.{});
    try testing.expectEqual(1, link.sessions);
    try testing.expectEqual(fixtures.transactions.len, link.program.stored_count);
    try testing.expectEqual(0, link.program.repeated);
    try testing.expectEqual(0, link.replication.kept_bytes());
}

test "a program that lists no table learns each one from the server, and gets each value as a text" {
    var link: Link = undefined;
    try run(&link, &.{ .takes_any_table = true });
    try testing.expectEqual(1, link.sessions);
    try testing.expectEqual(fixtures.transactions.len, link.program.stored_count);
    try testing.expectEqual(2, link.program.described.?.count);
    try testing.expect(link.server.stream.is_text);
}

test "a server keeps its log for a program that confirms nothing" {
    var link: Link = undefined;
    try run(&link, &.{ .confirms = false });
    try testing.expectEqual(1, link.database.log.slot.?.confirmed);
    try testing.expectEqual(link.database.log.end - 1, link.replication.kept_bytes());
}

const Direction = enum { to_server, to_client };
/// The one that is lost, and the one after it.
const sessions_most: usize = 2;

fn expect_every_byte(comptime direction: Direction, options: *const Options) !void {
    var link: Link = undefined;
    try run(&link, options);
    const bytes = @field(link.options, @tagName(direction)).delivered;
    for (0..bytes) |at| {
        errdefer std.debug.print("{t}, at the byte {d}, {d} sessions, {any}, {any}, {d}\n", .{ direction, at, link.sessions, link.closed, link.replication.refusal, link.program.stored_count });
        var cut = options.*;
        @field(cut, @tagName(direction)).cut_at = at;
        try run(&link, &cut);
        try testing.expectEqual(1, link.sessions);
        var ended = options.*;
        @field(ended, @tagName(direction)).end_at = at;
        try run(&link, &ended);
        try testing.expect(link.sessions <= sessions_most and link.program.stored_count == fixtures.transactions.len);
    }
}

test "a replication that is cut or lost at any byte misses no change" {
    inline for (.{ Direction.to_client, .to_server }) |direction| {
        for ([_]bool{ true, false }) |confirms| try expect_every_byte(direction, &.{ .confirms = confirms });
        try expect_every_byte(direction, &.{ .takes_any_table = true });
    }
}

test "the bytes of a replication can come in any pieces" {
    var link: Link = undefined;
    for (0..seeds) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        try run(&link, &.{ .to_client = .{ .seed = seed }, .to_server = .{ .seed = seed +% 1 }, .takes_any_table = seed % 2 == 0 });
    }
}

const seeds: usize = 200;

test "a byte that changes on its way ends no replication in a wrong state" {
    var link: Link = undefined;
    for ([_]bool{ false, true }) |takes_any_table| {
        try run(&link, &.{ .takes_any_table = takes_any_table });
        for (0..link.options.to_client.delivered) |at| for ([_]u8{ 0x01, 0x80, 0xff }) |with| {
            link.init(&.{ .changed_at = at, .changed_with = with, .takes_any_table = takes_any_table });
            // A change can hold another value then. The test is that nothing halts.
            link.run() catch {};
        };
    }
}

test "a notice, a warning or a setting can come between two changes" {
    var link: Link = undefined;
    const notice = "N\x00\x00\x00\x20SNOTICE\x00VNOTICE\x00C00000\x00Mhi\x00\x00";
    const warning = "N\x00\x00\x00\x22SWARNING\x00VWARNING\x00C01000\x00Mhi\x00\x00";
    const setting = "S\x00\x00\x00\x0fTimeZone\x00U\x00";
    try run(&link, &.{ .interruption = notice ++ warning ++ setting });
    try testing.expectEqual(1, link.sessions);
}

test "the server says itself what it does not allow" {
    var link: Link = undefined;
    link.init(&.{});
    link.database.log.may_replicate = false;
    try expect_refused(&link, .server, null);
    try testing.expectEqual(.insufficient_privilege, link.closed_by);
    link.init(&.{});
    link.database.log.slot = null;
    try expect_refused(&link, .server, null);
    try testing.expectEqual(.undefined_object, link.closed_by);
}

test "a replication needs a limit of the log and a publication" {
    var link: Link = undefined;
    link.init(&.{});
    link.database.log.limit_megabytes = -1;
    try expect_refused(&link, .unlimited_log, null);
    link.init(&.{ .accepts_unlimited_log = true });
    link.database.log.limit_megabytes = -1;
    try link.run();
    try link.check();
    try testing.expectEqual(null, link.replication.limit_bytes);
    link.init(&.{});
    link.database.log.publication = "others";
    try expect_refused(&link, .no_publication, null);
}

test "no change is passed over when the publication is younger than the slot" {
    var link: Link = undefined;
    for ([_]bool{ true, false }) |passes_over| {
        link.init(&.{});
        link.database.log.published_from = std.math.maxInt(u64);
        link.database.log.passes_over = passes_over;
        try expect_ended(&link, if (passes_over) .unusable else .server, .no_publication, null);
        try testing.expectEqual(0, link.program.stored_count);
    }
}

test "a table that the program does not know, or knows in another form, ends the replication" {
    const other: LogTable = .{ .id = 16_500, .schema = "shop", .name = "orders", .columns = fixtures.items.columns };
    var changed = fixtures.items;
    changed.columns = &.{ .{ .name = "id", .type_id = 20, .is_key = true }, .{ .name = "name", .type_id = 25 }, .{ .name = "text", .type_id = 23 } };
    const cases = [_]struct { *const LogTable, core.Cause, []const u8 }{
        .{ &other, .unlisted_table, "shop.orders" },
        .{ &changed, .type_mismatch, "shop.items" },
    };
    for (&cases) |*case| {
        var link: Link = undefined;
        const change: LogChange = .{ .kind = .insert, .tables = &.{case[0]}, .new = &.{ .null, .null, .null, .null } };
        link.init(&.{});
        link.database.log.commit(&.{change});
        try expect_refused(&link, case[1], case[2]);
    }
}

test "a change that is longer than the input ends the replication" {
    var link: Link = undefined;
    link.init(&.{});
    const text: LogValue = .{ .binary = "a" ** link.input.len };
    link.database.log.commit(&.{.{ .kind = .insert, .tables = &.{&fixtures.items}, .new = &.{ .null, .null, text, .null } }});
    try expect_refused(&link, .row_too_large, null);
}

test "a slot that is gone, dropped or made again ends the replication, and so does another server" {
    const Between = struct {
        pub fn gone(log: *Log) void {
            log.slot = null;
        }
        pub fn dropped(log: *Log) void {
            log.slot.?.is_lost = true;
        }
        pub fn made_again(log: *Log) void {
            log.commit(&.{});
            log.slot = .{ .name = "search", .confirmed = log.end };
        }
        pub fn other_server(log: *Log) void {
            log.system += 1;
        }
        pub fn older_timeline(log: *Log) void {
            log.timeline -= 1;
        }
        pub fn late_standby(log: *Log) void {
            log.fail_over(log.transactions[0].end, 1);
        }
        pub fn late_standby_that_wrote(log: *Log) void {
            late_standby(log);
            log.grow(1000);
        }
    };
    var link: Link = undefined;
    const declarations = @typeInfo(Between).@"struct".decls;
    comptime std.debug.assert(declarations.len == 7);
    inline for (declarations) |declaration| {
        errdefer std.debug.print("{s}\n", .{declaration.name});
        link.init(&.{ .lose_after = 2, .between = @field(Between, declaration.name) });
        link.database.log.timeline = 4;
        try expect_refused(&link, .slot_lost, null);
        try testing.expectEqual(2, link.sessions);
        try testing.expect(link.program.stored_count == 2);
    }
}

test "a replication goes on from a standby that has each commit of the program" {
    const Between = struct {
        fn take_over(log: *Log) void {
            log.fail_over(log.transactions[1].end, 1);
            log.fail_over(log.end, 1);
        }
    };
    var link: Link = undefined;
    // The old primary said that it had more log than the standby has.
    try run(&link, &.{ .lose_after = 2, .between = Between.take_over });
    try testing.expectEqual(2, link.sessions);
    try testing.expect(link.database.log.timeline == 3 and link.program.stored_count == fixtures.transactions.len);
}

test "a slot that another session uses is asked for again" {
    var link: Link = undefined;
    link.init(&.{});
    link.database.log.slot.?.owner = 99;
    try link.start_session();
    try testing.expect(!try link.run_session());
    try testing.expectEqual(null, link.replication.refusal);
    try testing.expectEqual(.object_in_use, link.closed_by);
    link.database.log.slot.?.owner = null;
    try link.run();
    try link.check();
}

test "a client answers a server that asks for it, while the program holds a change" {
    var link: Link = undefined;
    link.init(&.{});
    try link.start_session();
    link.commit_next();
    // The program takes no event after the first one, which says that the changes come.
    try testing.expect(try link.take_first_change());
    const statuses = link.server.stream.statuses;
    link.connection.send_status(true);
    link.move_status();
    try testing.expectEqual(statuses + 1, link.server.stream.statuses);
}

test "a client answers at once a server that asks whether it is there" {
    var link: Link = undefined;
    try start_quiet(&link);
    const statuses = link.server.stream.statuses;
    sim.server_replication.ask_reply(&link.server);
    try testing.expect(try link.run_session());
    try testing.expectEqual(statuses + 1, link.server.stream.statuses);
    try testing.expect(!link.server.stream.is_reply_due);
}

/// A session that has sent and confirmed all.
fn start_quiet(link: *Link) !void {
    link.init(&.{});
    try link.start_session();
    try testing.expect(try link.run_session());
}

test "the places that a program confirms while the socket is busy go out as one" {
    var link: Link = undefined;
    try start_quiet(&link);
    const statuses = link.server.stream.statuses;
    for (0..seeds) |_| link.connection.send_status(false);
    link.move_status();
    link.move_status();
    try testing.expectEqual(statuses + 2, link.server.stream.statuses);
    try testing.expectEqual(0, link.connection.send_buffer().len);
}

test "a client that leaves tells the server of a quiet log" {
    var link: Link = undefined;
    try start_quiet(&link);
    link.database.log.grow(1);
    link.server.turn(0);
    try testing.expect(link.move());
    try testing.expectEqual(null, link.connection.next());
    try testing.expect(link.database.log.slot.?.confirmed < link.database.log.end);
    try link.send_terminate();
    try testing.expectEqual(link.database.log.end, link.database.log.slot.?.confirmed);
}

test "a server ends no copy that it did not start" {
    // The second one has the body of another message.
    for ([_][]const u8{ "c\x00\x00\x00\x04", "c\x00\x00\x00\x0dSELECT 1\x00" }) |bytes| {
        var link: Link = undefined;
        link.init(&.{});
        try link.start_session();
        for (0..limits.rounds_max) |_| {
            if (link.connection.phase == .ready) break;
            _ = link.move();
            _ = link.connection.next();
        }
        try testing.expectEqual(.identifying, link.replication.stage);
        const free = link.connection.receive_buffer();
        @memcpy(free[0..bytes.len], bytes);
        link.connection.received(bytes.len);
        try testing.expectEqual(.protocol, link.connection.next().?.closed.cause);
    }
}

test "a program that comes to an old slot gets what the server still has for it" {
    var link: Link = undefined;
    link.init(&.{});
    for (0..2) |_| link.commit_next();
    link.database.log.slot.?.confirmed = link.database.log.transactions[0].end;
    try link.start_session();
    try testing.expect(try link.take_first_change());
    try testing.expectEqual(link.database.log.transactions[1].id, link.replication.change.kind.begin.transaction_id);
}

test "a program confirms only what came" {
    var link: Link = undefined;
    try run(&link, &.{});
    const last = link.program.position.?;
    try testing.expect(link.replication.confirm(last));
    try testing.expect(!link.replication.confirm(@enumFromInt(@intFromEnum(last) + 1)));
}
