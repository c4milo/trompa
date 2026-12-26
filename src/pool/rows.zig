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
        /// They lie in the connection, which must learn of a row that breaks the protocol.
        rows: *connection.Rows,
        row: ?wire.row.Row = null,
        /// The statement of the last `next`, once it was the right one.
        asked: ?*const value.Description = null,
    },

    /// The next row of the statement `S`, or null after the last one. Its slices are valid as long as the event.
    pub fn next(self: *Rows, comptime S: type) Error!?S.Row {
        const statement = self.internal.statement orelse return error.WrongStatement;
        // The answer is the same for each row.
        if (self.internal.asked != &S.description) {
            if (!is_same(statement, &S.description)) return error.WrongStatement;
            self.internal.asked = &S.description;
        }
        const rows = self.internal.rows;
        const row = rows.take() orelse return null;
        var result: S.Row = undefined;
        // This reads the length of each value, so it finds a row that breaks the protocol. Then the request fails next.
        S.read_into(row.values, &result) catch |err| return if (rows.refuses(&row)) null else err;
        return result;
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
        // The id of a type with a name is another one in each database, and nothing has asked for it here.
        if (type_ids.len == 0) @compileError("trompa: only a `Statement` reads " ++ @typeName(T) ++ "; cast the column to a type that is built in");
        if (self.internal.statement != null) return error.WrongStatement;
        const row = &(self.internal.row orelse return error.NoColumn);
        if (column >= @min(row.column_count, self.internal.rows.column_type_ids.len)) return error.NoColumn;
        const field: value.Field = .{ .name = "", .type_ids = type_ids };
        if (!field.accepts(self.internal.rows.column_type_ids[column], &.{})) return error.WrongType;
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

fn given_rows(column_type_ids: []const u32, column_count: usize, messages: []const u8) connection.Rows {
    return .{ .part = 0, .column_type_ids = column_type_ids, .column_count = column_count, .messages = messages };
}

test "a row that breaks the protocol ends the rows, and a value of another form does not" {
    const row = "D\x00\x00\x00\x17\x00\x02\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x01a";
    const count_at = "D\x00\x00\x00\x17\x00".len;
    const first_length_at = count_at + "\x02\x00\x00\x00".len;
    const second_length_at = row.len - "\x01a".len;
    const statements = [_]?*const value.Description{ &Item.description, null };
    for ([_]usize{ count_at, first_length_at, second_length_at }) |at| {
        for (statements) |statement| {
            var broken = row.*;
            broken[at] ^= 0x04;
            var given = given_rows(&.{ int8_id, text_id }, 2, &(broken ++ row.*));
            var rows: Rows = .{ .part = 0, .internal = .{ .statement = statement, .rows = &given } };
            // The row behind it is right, and it does not come.
            for (0..2) |_| try testing.expect(if (statement == null) !rows.advance() else try rows.next(Item) == null);
            try testing.expect(given.is_broken and !given.finish());
        }
    }
    // A NULL that the program does not take comes before a length that is too long. The length counts.
    const both = "D\x00\x00\x00\x0f\x00\x02\xff\xff\xff\xff\x00\x00\x00\x09a";
    var given_both = given_rows(&.{}, 2, both);
    var rows_both: Rows = .{ .part = 0, .internal = .{ .statement = &Item.description, .rows = &given_both } };
    try testing.expectEqual(null, try rows_both.next(Item));
    try testing.expect(!given_both.finish());
    // This text is not UTF-8, and the row has its right form.
    var wrong = row.*;
    wrong[row.len - 1] = 0xff;
    var given = given_rows(&.{}, 2, &(wrong ++ row.*));
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = &Item.description, .rows = &given } };
    try testing.expectError(error.InvalidUtf8, rows.next(Item));
    try testing.expectEqual(7, (try rows.next(Item)).?.id);
    try testing.expect(given.finish());
}

test "the rows of a statement read as its type, and as no other" {
    var given = given_rows(&.{}, 2, two_rows);
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = &Item.description, .rows = &given } };
    try testing.expectError(error.WrongStatement, rows.next(Twin));
    try testing.expectError(error.WrongStatement, rows.next(Renamed));
    try testing.expectEqualStrings("a", (try rows.next(Item)).?.name.?);
    try testing.expectError(error.WrongStatement, rows.next(Twin));
    try testing.expectError(error.WrongStatement, rows.get(i64, 0));
    const second = (try rows.next(Item)).?;
    try testing.expect(second.id == 8 and second.name == null);
    try testing.expectEqual(null, try rows.next(Item));
}

test "the rows of a statement with no column read as its type" {
    const bare_rows = "D\x00\x00\x00\x06\x00\x00" ** 2;
    const kept: value.Description = Bare.description;
    var given = given_rows(&.{}, 0, bare_rows);
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = &kept, .rows = &given } };
    try testing.expectError(error.WrongStatement, rows.next(Item));
    for (0..2) |_| try testing.expect(try rows.next(Bare) != null);
    try testing.expectEqual(null, try rows.next(Bare));
}

test "a column of SQL that is known at run time is read by its index and its type" {
    var given = given_rows(&.{ int8_id, text_id }, 2, two_rows);
    var rows: Rows = .{ .part = 0, .internal = .{ .statement = null, .rows = &given } };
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
