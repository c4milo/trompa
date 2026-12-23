//! The rows of an event (docs/design.md §4, "Events"). They lie in the memory of a connection.
const std = @import("std");
const connection = @import("connection");
const value = @import("value");
const wire = @import("wire");

pub const Error = value.ReadError || error{
    /// The rows are of another statement.
    WrongStatement,
    /// The column has another type than the program asks for.
    WrongType,
    /// The result has no such column, or no row was taken.
    NoColumn,
};

pub const Rows = struct {
    /// The statement of a batch that gives the rows. Zero for a request with one statement.
    part: u8,
    /// For trompa alone.
    internal: struct {
        /// Null for SQL that is known only at run time.
        statement: ?*const value.Description,
        rows: connection.Rows,
        row: ?wire.row.Row = null,
    },

    /// The next row of the statement `S`, or null after the last one. Its slices are valid as long as the event.
    pub fn next(self: *Rows, comptime S: type) Error!?S.Row {
        const statement = self.internal.statement orelse return error.WrongStatement;
        if (!is_same(statement, &S.description)) return error.WrongStatement;
        const row = self.internal.rows.next() orelse return null;
        return try S.read_row(row.values);
    }

    /// Goes to the next row, whose columns `get` then reads. False after the last one.
    pub fn advance(self: *Rows) bool {
        self.internal.row = self.internal.rows.next();
        return self.internal.row != null;
    }

    /// The value of a column of SQL that is known only at run time. The first column has the index 0. The rows of a
    /// `Statement` read with `next`.
    pub fn get(self: *const Rows, comptime T: type, column: usize) Error!T {
        const type_ids = comptime value.column_type_ids(T) orelse @compileError("trompa: no column reads as " ++ @typeName(T));
        if (self.internal.statement != null) return error.WrongStatement;
        const row = &(self.internal.row orelse return error.NoColumn);
        if (column >= @min(row.column_count, self.internal.rows.column_type_ids.len)) return error.NoColumn;
        const field: value.Field = .{ .name = "", .type_ids = type_ids };
        if (!field.accepts(self.internal.rows.column_type_ids[column])) return error.WrongType;
        var columns = row.columns();
        for (0..column) |_| _ = columns.take();
        return value.read_column(T, columns.take());
    }
};

/// Two statements can share their SQL or their columns, but not both. An empty list of columns has no address of its
/// own, so there the SQL alone says whose the rows are.
fn is_same(one: *const value.Description, other: *const value.Description) bool {
    if (one.sql.ptr != other.sql.ptr or one.columns.len != other.columns.len) return false;
    return one.columns.len == 0 or one.columns.ptr == other.columns.ptr;
}

// Tests.

const testing = std.testing;
const int8_id: u32 = 20;
const text_id: u32 = 25;
const two_rows = "D\x00\x00\x00\x17\x00\x02\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x01a" ++
    "D\x00\x00\x00\x16\x00\x02\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x08\xff\xff\xff\xff";
const Item = value.Statement("SELECT", struct {}, struct { id: i64, name: ?[]const u8 });
const Renamed = value.Statement("SELECT", struct {}, struct { id: i64, name: []const u8, more: bool });
const Bare = value.Statement("SELECT", struct {}, struct {});
const Twin = value.Statement("SELECT 2", struct {}, struct { id: i64, name: ?[]const u8 });

test "the rows of a statement read as its type, and as no other" {
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = &Item.description, .rows = .{ .part = 0, .column_type_ids = &.{}, .messages = two_rows } } };
    try testing.expectError(error.WrongStatement, rows.next(Twin));
    try testing.expectError(error.WrongStatement, rows.next(Renamed));
    try testing.expectEqualStrings("a", (try rows.next(Item)).?.name.?);
    try testing.expectError(error.WrongStatement, rows.get(i64, 0));
    const second = (try rows.next(Item)).?;
    try testing.expect(second.id == 8 and second.name == null);
    try testing.expectEqual(null, try rows.next(Item));
}

test "the rows of a statement with no column read as its type" {
    const bare_rows = "D\x00\x00\x00\x06\x00\x00" ** 2;
    const kept: value.Description = Bare.description;
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = &kept, .rows = .{ .part = 0, .column_type_ids = &.{}, .messages = bare_rows } } };
    try testing.expectError(error.WrongStatement, rows.next(Item));
    for (0..2) |_| try testing.expect(try rows.next(Bare) != null);
    try testing.expectEqual(null, try rows.next(Bare));
}

test "a column of SQL that is known at run time is read by its index and its type" {
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = null, .rows = .{ .part = 0, .column_type_ids = &.{ int8_id, text_id }, .messages = two_rows } } };
    try testing.expectError(error.WrongStatement, rows.next(Item));
    try testing.expectError(error.NoColumn, rows.get(i64, 0));
    try testing.expect(rows.advance());
    try testing.expectEqual(7, try rows.get(i64, 0));
    try testing.expectEqualStrings("a", try rows.get([]const u8, 1));
    try testing.expectError(error.WrongType, rows.get(i32, 0));
    try testing.expectError(error.NoColumn, rows.get(i64, 2));
    try testing.expect(rows.advance());
    try testing.expectError(error.UnexpectedNull, rows.get([]const u8, 1));
    try testing.expectEqual(null, try rows.get(?[]const u8, 1));
    try testing.expect(!rows.advance());
}
