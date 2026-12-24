//! A table of the program, joined with what a server says of it (docs/design.md §4, "Logical replication", rule 6).
const std = @import("std");
const assert = std.debug.assert;
const value = @import("value");
const wire = @import("wire");
const Described = wire.change.Table;
const Field = value.Field;
const Table = value.replicated.Table;

pub const TableLink = struct {
    table: *const Table,
    /// Where the value of each field is in a row of the server. The fields of the key come first.
    columns: []u16,
    /// The number by which the changes name the table. Null until the server has described it in this session.
    id: ?u32 = null,
    column_count: u16 = 0,

    /// How many columns a link has.
    pub fn columns_len(table: *const Table) usize {
        return table.key.len + table.row.len;
    }

    /// Whether the server speaks of this table.
    pub fn is_of(self: *const TableLink, described: *const Described) bool {
        return std.mem.eql(u8, self.table.schema, described.schema) and std.mem.eql(u8, self.table.name, described.name);
    }

    /// Takes what the server says of the table. It says so again when the table changed. False says that a column is not
    /// there, that it has another type, or that the key is another one.
    pub fn join(self: *TableLink, described: *const Described) bool {
        assert(self.columns.len == columns_len(self.table));
        self.id = described.id;
        self.column_count = described.column_count;
        const key_places = self.columns[0..self.table.key.len];
        const row_places = self.columns[self.table.key.len..];
        return has_whole_key(described, self.table.key) and place(self.table.key, key_places, described, true) and place(self.table.row, row_places, described, false);
    }
};

/// Finds each field among the columns.
fn place(fields: []const Field, places: []u16, described: *const Described, is_key: bool) bool {
    for (fields, places) |*field, *found| {
        found.* = find(field, described, is_key) orelse return false;
    }
    return true;
}

fn find(field: *const Field, described: *const Described, is_key: bool) ?u16 {
    var columns = described.columns();
    for (0..described.column_count) |index| {
        const column = columns.take();
        if (!std.mem.eql(u8, column.name, field.name)) continue;
        return if (field.accepts(column.type_id, &.{}) and (column.is_key or !is_key)) @intCast(index) else null;
    }
    return null;
}

/// A key without one of its columns can name more than one row. A program that takes inserts alone names none of them.
fn has_whole_key(described: *const Described, key: []const Field) bool {
    if (key.len == 0) return true;
    // Each column is of the key then, and the program says which of them name a row.
    if (described.identity == .whole_row) return true;
    var columns = described.columns();
    var count: usize = 0;
    for (0..described.column_count) |_| count += @intFromBool(columns.take().is_key);
    return count == key.len;
}

// Tests.

const testing = std.testing;
const Items = value.Replicated("shop.items", struct { id: i64 }, struct { name: []const u8, id: i64 });

const Column = struct { name: []const u8, type_id: u32, is_key: bool = false };
const int8: u32 = 20;
const text: u32 = 25;
const buffer_bytes: usize = 256;
const items_id: u32 = 7;
const Places = [TableLink.columns_len(&Items.table)]u16;

fn describe(buffer: []u8, identity: Described.Identity, columns: []const Column) !Described {
    var writer: @import("core").Writer = .init(buffer);
    for (columns) |*column| {
        try writer.int(u8, @intFromBool(column.is_key));
        try writer.string(column.name);
        try writer.int(u32, column.type_id);
        try writer.int(i32, -1);
    }
    return .{ .id = items_id, .schema = "shop", .name = "items", .identity = identity, .column_count = @intCast(columns.len), .columns_left = writer.written() };
}

fn joins(identity: Described.Identity, columns: []const Column) !bool {
    var buffer: [buffer_bytes]u8 = undefined;
    var places: Places = undefined;
    var link: TableLink = .{ .table = &Items.table, .columns = &places };
    return link.join(&try describe(&buffer, identity, columns));
}

test "each field has its place, and a column that the program does not name has none" {
    var buffer: [buffer_bytes]u8 = undefined;
    var places: Places = undefined;
    var link: TableLink = .{ .table = &Items.table, .columns = &places };
    const described = try describe(&buffer, .primary_key, &.{ .{ .name = "added", .type_id = text }, .{ .name = "id", .type_id = int8, .is_key = true }, .{ .name = "name", .type_id = text } });
    try testing.expect(link.is_of(&described) and link.join(&described));
    try testing.expectEqualSlices(u16, &.{ 1, 2, 1 }, &places);
    try testing.expect(link.id.? == items_id and link.column_count == 3);
    var other = described;
    other.schema = "public";
    try testing.expect(!link.is_of(&other));
    other = described;
    other.name = "item";
    try testing.expect(!link.is_of(&other));
}

test "a table of another form is refused" {
    const id: Column = .{ .name = "id", .type_id = int8, .is_key = true };
    const name: Column = .{ .name = "name", .type_id = text };
    try testing.expect(try joins(.primary_key, &.{ id, name }));
    // A column is not there, or it has another type.
    try testing.expect(!try joins(.primary_key, &.{id}));
    try testing.expect(!try joins(.primary_key, &.{ id, .{ .name = "name", .type_id = int8 } }));
    // The key is another column, or it has one more.
    try testing.expect(!try joins(.nothing, &.{ .{ .name = "id", .type_id = int8 }, name }));
    try testing.expect(!try joins(.index, &.{ .{ .name = "id", .type_id = int8 }, .{ .name = "name", .type_id = text, .is_key = true } }));
    try testing.expect(!try joins(.primary_key, &.{ id, .{ .name = "name", .type_id = text, .is_key = true } }));
    try testing.expect(try joins(.whole_row, &.{ id, .{ .name = "name", .type_id = text, .is_key = true } }));
}
