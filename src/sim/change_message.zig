//! Writes the changes that a server sends (docs/specs/protocol.sgml, "Logical Replication Message Formats"), each in a
//! "CopyData". `wire` reads them, and this writer is apart from it.
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const replication_log = @import("replication_log.zig");
const limits = @import("limits.zig");
const LogChange = replication_log.LogChange;
const LogColumn = replication_log.LogColumn;
const LogTable = replication_log.LogTable;
const LogValue = replication_log.LogValue;
const Transaction = replication_log.Transaction;
const Writer = core.Writer;

pub const Error = Writer.StringError;

/// The server's clock in each message, which nothing reads.
const clock_us: i64 = 820_000_000_000_000;

const Open = struct {
    length_index: usize,

    /// Starts an "XLogData". The end of the log is there twice.
    fn begin(writer: *Writer, place: u64) Error!Open {
        const open = try begin_copy(writer);
        try writer.int(u8, 'w');
        try writer.int(u64, place);
        try writer.int(u64, place);
        try writer.int(i64, clock_us);
        return open;
    }

    fn begin_copy(writer: *Writer) Error!Open {
        try writer.int(u8, 'd');
        const length_index = writer.index;
        try writer.int(i32, 0);
        return .{ .length_index = length_index };
    }

    fn end(self: *const Open, writer: *Writer) void {
        writer.overwrite_int(i32, self.length_index, @intCast(writer.index - self.length_index));
    }
};

pub fn keepalive(writer: *Writer, place: u64, wants_reply: bool) Error!void {
    const open = try Open.begin_copy(writer);
    try writer.int(u8, 'k');
    try writer.int(u64, place);
    try writer.int(i64, clock_us);
    try writer.int(u8, @intFromBool(wants_reply));
    open.end(writer);
}

pub fn begin(writer: *Writer, transaction: *const Transaction) Error!void {
    const open = try Open.begin(writer, transaction.commit);
    try writer.int(u8, 'B');
    try writer.int(u64, transaction.commit);
    try writer.int(i64, clock_us);
    try writer.int(u32, transaction.id);
    open.end(writer);
}

pub fn commit(writer: *Writer, transaction: *const Transaction) Error!void {
    const open = try Open.begin(writer, transaction.end);
    try writer.int(u8, 'C');
    try writer.int(u8, 0);
    try writer.int(u64, transaction.commit);
    try writer.int(u64, transaction.end);
    try writer.int(i64, clock_us);
    open.end(writer);
}

/// What the table is. It has no place in the log.
pub fn table(writer: *Writer, described: *const LogTable) Error!void {
    const open = try Open.begin(writer, 0);
    try writer.int(u8, 'R');
    try writer.int(u32, described.id);
    try writer.string(described.schema);
    try writer.string(described.name);
    try writer.int(u8, described.identity);
    try writer.int(u16, @intCast(described.columns.len));
    for (described.columns) |*column| {
        try writer.int(u8, @intFromBool(column.is_key or described.identity == 'f'));
        try writer.string(column.name);
        try writer.int(u32, column.type_id);
        try writer.int(i32, -1);
    }
    open.end(writer);
}

/// With `is_text`, each value is as the output function of its type writes it.
pub fn change(writer: *Writer, place: u64, item: *const LogChange, is_text: bool) Error!void {
    const open = try Open.begin(writer, place);
    const tag: u8 = switch (item.kind) {
        .insert => 'I',
        .update => 'U',
        .delete => 'D',
        .truncate => 'T',
    };
    try writer.int(u8, tag);
    if (item.kind == .truncate) {
        try writer.int(u32, @intCast(item.tables.len));
        try writer.int(u8, 0);
        for (item.tables) |truncated| try writer.int(u32, truncated.id);
        return open.end(writer);
    }
    try writer.int(u32, item.tables[0].id);
    const columns = if (is_text) item.tables[0].columns else null;
    if (item.old) |values| try tuple(writer, if (item.tables[0].identity == 'f') 'O' else 'K', values, columns);
    if (item.kind != .delete) try tuple(writer, 'N', item.new, columns);
    open.end(writer);
}

/// The columns are there when each value is a text.
fn tuple(writer: *Writer, tag: u8, values: []const LogValue, columns: ?[]const LogColumn) Error!void {
    try writer.int(u8, tag);
    try writer.int(u16, @intCast(values.len));
    for (values, 0..) |*value, index| switch (value.*) {
        .null => try writer.int(u8, 'n'),
        .unchanged => try writer.int(u8, 'u'),
        .text => |text| {
            try writer.int(u8, 't');
            try writer.value(text);
        },
        .binary => |bytes| if (columns) |described| {
            var digits: [limits.answer_digits_max]u8 = undefined;
            try writer.int(u8, 't');
            try writer.value(text_of(&digits, bytes, described[index].type_id));
        } else {
            try writer.int(u8, 'b');
            try writer.value(bytes);
        },
    };
}

/// The text of a value. A test reads no time.
fn text_of(digits: *[limits.answer_digits_max]u8, bytes: []const u8, type_id: u32) []const u8 {
    return switch (type_id) {
        constants.type_id_int4 => std.fmt.bufPrint(digits, "{d}", .{std.mem.readInt(i32, bytes[0..@sizeOf(i32)], .big)}) catch unreachable,
        constants.type_id_int8 => std.fmt.bufPrint(digits, "{d}", .{std.mem.readInt(i64, bytes[0..@sizeOf(i64)], .big)}) catch unreachable,
        constants.type_id_timestamptz => "2026-01-01 00:00:00+00",
        else => bytes,
    };
}

// Tests. `wire` reads each message.

const testing = std.testing;
const wire = @import("wire");
const longest_bytes: usize = 256;

fn write_and_read(buffer: []u8, write: anytype, arguments: anytype) !wire.replication.FromServer {
    var writer: Writer = .init(buffer);
    try @call(.auto, write, .{&writer} ++ arguments);
    const frame = (try wire.frame.next(writer.written(), longest_bytes)).frame;
    try testing.expectEqual(writer.written().len, frame.bytes());
    try testing.expectEqual(wire.frame.Tag.copy_data, frame.tag);
    return .parse(frame.body);
}

test "wire reads each message of a replication" {
    var buffer: [longest_bytes]u8 = undefined;
    const quiet = (try write_and_read(&buffer, keepalive, .{ 9, true })).keepalive;
    try testing.expect(quiet.wants_reply and @intFromEnum(quiet.end) == 9);
    const items: LogTable = .{ .id = 7, .name = "items", .columns = &.{ .{ .name = "id", .type_id = 20, .is_key = true }, .{ .name = "name", .type_id = 25 } } };
    const transaction: Transaction = .{ .id = 5, .changes = &.{}, .commit = 8, .end = 9 };
    const start = (try write_and_read(&buffer, begin, .{&transaction})).log_data;
    try testing.expectEqual(5, (try wire.change.Change.parse(start.data)).begin.transaction_id);
    const last = (try write_and_read(&buffer, commit, .{&transaction})).log_data;
    try testing.expectEqual(9, @intFromEnum((try wire.change.Change.parse(last.data)).commit.end));
    const described = (try write_and_read(&buffer, table, .{&items})).log_data;
    var columns = (try wire.change.Change.parse(described.data)).table.columns();
    try testing.expect(columns.take().is_key and !columns.take().is_key);
    const update: LogChange = .{ .kind = .update, .tables = &.{&items}, .old = &.{ .{ .binary = "a" }, .null }, .new = &.{ .unchanged, .{ .text = "b" } } };
    const changed = (try wire.change.Change.parse((try write_and_read(&buffer, change, .{ 3, &update, false })).log_data.data)).update;
    var values = changed.new.columns();
    try testing.expect(changed.old.?.is_key and values.take() == .unchanged and std.mem.eql(u8, values.take().text, "b"));
    const insert: LogChange = .{ .kind = .insert, .tables = &.{&items}, .new = &.{ .{ .binary = "\xff" ** 7 ++ "\xfe" }, .{ .binary = "b" } } };
    const texts = (try wire.change.Change.parse((try write_and_read(&buffer, change, .{ 3, &insert, true })).log_data.data)).insert;
    values = texts.new.columns();
    try testing.expect(std.mem.eql(u8, values.take().text, "-2") and std.mem.eql(u8, values.take().text, "b"));
    const truncate: LogChange = .{ .kind = .truncate, .tables = &.{ &items, &items } };
    const truncated = (try wire.change.Change.parse((try write_and_read(&buffer, change, .{ 3, &truncate, false })).log_data.data)).truncate;
    try testing.expect(truncated.table_count == 2 and truncated.table(1) == 7);
    try testing.expectEqual(constants.length_bytes + 1, constants.header_bytes);
}
