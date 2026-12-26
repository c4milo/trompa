//! What a server says of itself before it sends its changes: the rows that answer the commands of
//! `replication_command.zig`. Each value of them is a text.
const std = @import("std");
const core = @import("core");
const wire = @import("wire");
const constants = @import("../constants.zig");
const limits = @import("../limits.zig");
const Name = @import("replication_command.zig").Name;
const Position = core.Position;
const Row = wire.row.Row;

/// The answer to IDENTIFY_SYSTEM. A database makes `system` when it is made, and each of its standbys has the same one.
pub const Identity = struct {
    system: u64,
    /// The log of a database starts a new timeline each time that a standby becomes the primary.
    timeline: u32,
    /// How far the log goes.
    end: Position,

    /// Null for another row.
    pub fn parse(row: *const Row) ?Identity {
        if (row.column_count != column_count) return null;
        var columns = row.columns();
        return .{
            .system = number_of(u64, columns.take()) orelse return null,
            .timeline = number_of(u32, columns.take()) orelse return null,
            .end = Position.parse(columns.take() orelse return null) orelse return null,
        };
    }

    /// The last column is the name of the database.
    const column_count: u16 = 4;
};

/// What the server has of the names that the program gave.
pub const SlotState = struct {
    /// The place that the slot has confirmed. Null when there is no such slot.
    confirmed: ?Position,
    /// Whether the server has dropped log that the slot needs.
    is_lost: bool,
    /// How much log the server keeps for a slot. Null when it sets no limit.
    limit_bytes: ?u64,
    has_publication: bool,

    /// Null for another row.
    pub fn parse(row: *const Row) ?SlotState {
        if (row.column_count != column_count) return null;
        var columns = row.columns();
        const name = columns.take();
        // A slot of physical replication has no such place. The server then says that it is of the wrong kind.
        const place = Position.parse(columns.take() orelse "0/0") orelse return null;
        const status = columns.take() orelse "";
        const limit = number_of(i64, columns.take()) orelse return null;
        // What `transaction_timeout` is now.
        _ = columns.take();
        const has_publication = columns.take() orelse return null;
        return .{
            .confirmed = if (name == null) null else place,
            .is_lost = std.mem.eql(u8, status, "lost"),
            .limit_bytes = if (limit < 0) null else @as(u64, @intCast(limit)) *| constants.megabyte,
            .has_publication = std.mem.eql(u8, has_publication, "t"),
        };
    }

    const column_count: u16 = 6;
};

/// The answer to CREATE_REPLICATION_SLOT: where the slot is, and the snapshot of the database at that place.
pub const NewSlot = struct {
    position: Position,
    snapshot: Name,

    /// Null for another row.
    pub fn parse(row: *const Row) ?NewSlot {
        if (row.column_count != column_count) return null;
        var columns = row.columns();
        // The name of the slot.
        _ = columns.take();
        const position = Position.parse(columns.take() orelse return null) orelse return null;
        const snapshot = columns.take() orelse return null;
        return if (is_snapshot_name(snapshot)) .{ .position = position, .snapshot = .of(snapshot) } else null;
    }

    /// The last column is the plugin.
    const column_count: u16 = 4;
};

/// Whether `text` is the name of a snapshot, such as `00000003-0000001B-1`: `ExportSnapshot` in snapmgr.c. A program writes it into
/// its SQL, so no other byte is in it.
fn is_snapshot_name(text: []const u8) bool {
    if (text.len == 0 or text.len > limits.name_bytes_max) return false;
    for (text) |byte| switch (byte) {
        '0'...'9', 'A'...'F', '-' => {},
        else => return false,
    };
    return true;
}

/// The answer to TIMELINE_HISTORY: where the log left `timeline`. Null when it was never on it. Each line has a timeline
/// and the place of its end: `readTimeLineHistory` in timeline.c.
pub fn end_of_timeline(row: *const Row, timeline: u32) ?Position {
    if (row.column_count != history_columns) return null;
    var columns = row.columns();
    _ = columns.take();
    var lines = std.mem.splitScalar(u8, columns.take() orelse return null, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const found = number_of(u32, words.next()) orelse continue;
        if (found == timeline) return Position.parse(words.next() orelse return null);
    }
    return null;
}

/// The name of the file, and what it holds.
const history_columns: u16 = 2;

fn number_of(comptime Int: type, text: ?[]const u8) ?Int {
    return std.fmt.parseInt(Int, text orelse return null, constants.decimal_base) catch null;
}

// Tests.

const testing = std.testing;
const buffer_bytes: usize = 512;

/// A row of texts, where null is NULL.
fn row_of(buffer: []u8, values: []const ?[]const u8) !Row {
    var writer: core.Writer = .init(buffer);
    for (values) |value| if (value) |text| try writer.value(text) else try writer.null_value();
    return .{ .column_count = @intCast(values.len), .values = writer.written() };
}

test "a server says which one it is" {
    var buffer: [buffer_bytes]u8 = undefined;
    const identity = Identity.parse(&try row_of(&buffer, &.{ "7521034417822934120", "3", "0/14F0A10", "shop" })).?;
    try testing.expectEqual(Identity{ .system = 7_521_034_417_822_934_120, .timeline = 3, .end = @enumFromInt(0x14f_0a10) }, identity);
    for ([_][4]?[]const u8{ .{ null, "3", "0/1", null }, .{ "7", "x", "0/1", null }, .{ "7", "3", "1", null }, .{ "7", "3", null, null } }) |values| {
        try testing.expectEqual(null, Identity.parse(&try row_of(&buffer, &values)));
    }
    try testing.expectEqual(null, Identity.parse(&try row_of(&buffer, &.{ "7", "3", "0/1" })));
}

test "a server says what it has of the slot" {
    var buffer: [buffer_bytes]u8 = undefined;
    const good = SlotState.parse(&try row_of(&buffer, &.{ "search", "0/20", "reserved", "64", "0", "t" })).?;
    try testing.expectEqual(SlotState{ .confirmed = @enumFromInt(0x20), .is_lost = false, .limit_bytes = 64 * constants.megabyte, .has_publication = true }, good);
    const none = SlotState.parse(&try row_of(&buffer, &.{ null, null, null, "-1", "0", "f" })).?;
    try testing.expectEqual(SlotState{ .confirmed = null, .is_lost = false, .limit_bytes = null, .has_publication = false }, none);
    const lost = SlotState.parse(&try row_of(&buffer, &.{ "search", "0/20", "lost", "0", "0", "t" })).?;
    try testing.expect(lost.is_lost and lost.limit_bytes.? == 0);
    const physical = SlotState.parse(&try row_of(&buffer, &.{ "search", null, null, "64", "0", "t" })).?;
    try testing.expectEqual(@as(Position, @enumFromInt(0)), physical.confirmed.?);
    for ([_][6]?[]const u8{ .{ "s", "20", null, "64", "0", "t" }, .{ "s", "0/20", null, null, "0", "t" }, .{ "s", "0/20", null, "64MB", "0", "t" }, .{ "s", "0/20", null, "64", "0", null } }) |values| {
        try testing.expectEqual(null, SlotState.parse(&try row_of(&buffer, &values)));
    }
    try testing.expectEqual(null, SlotState.parse(&try row_of(&buffer, &.{"search"})));
}

test "a server says where a new slot is, and names its snapshot" {
    var buffer: [buffer_bytes]u8 = undefined;
    const made = NewSlot.parse(&try row_of(&buffer, &.{ "search", "0/14F0A10", "00000003-0000001B-1", "pgoutput" })).?;
    try testing.expectEqual(@as(Position, @enumFromInt(0x14f_0a10)), made.position);
    try testing.expectEqualStrings("00000003-0000001B-1", made.snapshot.view());
    const longest = "A" ** limits.name_bytes_max;
    try testing.expect(is_snapshot_name(longest));
    // A name is in the SQL of the program, so it cannot hold a quote.
    for ([_]?[]const u8{ null, "", "1'1", longest ++ "A" }) |name| {
        try testing.expectEqual(null, NewSlot.parse(&try row_of(&buffer, &.{ "search", "0/1", name, "pgoutput" })));
    }
    try testing.expectEqual(null, NewSlot.parse(&try row_of(&buffer, &.{ "search", null, "1-1", "pgoutput" })));
    try testing.expectEqual(null, NewSlot.parse(&try row_of(&buffer, &.{ "search", "0/1", "1-1" })));
}

test "a history says where each timeline ended" {
    var buffer: [buffer_bytes]u8 = undefined;
    const text = "1\t0/3000158\tno recovery target specified\n\n2\t0/5000000\tbefore 2026-12-24 00:00:00+00\n";
    const row = try row_of(&buffer, &.{ "00000003.history", text });
    try testing.expectEqual(@as(Position, @enumFromInt(0x300_0158)), end_of_timeline(&row, 1).?);
    try testing.expectEqual(@as(Position, @enumFromInt(0x500_0000)), end_of_timeline(&row, 2).?);
    try testing.expectEqual(null, end_of_timeline(&row, 3));
    try testing.expectEqual(null, end_of_timeline(&try row_of(&buffer, &.{ "x", "2\t0/1\tno recovery target specified\n" }), 1));
    for ([_][]const ?[]const u8{ &.{ "x", null }, &.{ "x", "1" }, &.{ "x", "1\tplace" }, &.{"1\t0/1"}, &.{ "x", "# 1 0/1\n" } }) |values| {
        try testing.expectEqual(null, end_of_timeline(&try row_of(&buffer, values), 1));
    }
}
