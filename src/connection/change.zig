//! One change of a table, as a program reads it (docs/design.md §4, "Logical replication").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const value = @import("value");
const wire = @import("wire");
const TableLink = @import("replication/replication_table.zig").TableLink;
const Sent = value.replicated.Sent;
const ListedTable = value.replicated.Table;
const Truncate = wire.change.Truncate;
const Tuple = wire.change.Tuple;

/// Why a change does not give a row.
pub const ChangeError = value.replicated.ReadError || error{
    /// The change is of another table, or the type is not the one in `Options.replicated`.
    WrongTable,
    /// The change has no such row: a delete has no new one, and a truncate names no row.
    NoRow,
};

/// A change, or the start or the end of a transaction. It is valid until the next event.
pub const Change = struct {
    kind: Kind,
    /// For trompa alone.
    internal: struct {
        links: []const TableLink = &.{},
        link: ?*const TableLink = null,
        table_id: ?u32 = null,
        truncated: ?Truncate = null,
        new: ?Tuple = null,
        old: ?wire.change.Old = null,
    } = .{},

    pub const Kind = union(enum) {
        begin: Begin,
        insert,
        update,
        delete,
        /// The table has no row any more. One change can be of more than one table.
        truncate,
        /// What the server says of a table, in a pool with `Options.replicates_any_table`. It comes before the first change of
        /// the table in each session, and again before the next change after the table changed. The changes name it by its id.
        table: Table,
        /// The place that the program confirms, once it has stored the transaction.
        commit: core.Position,
    };

    pub const Table = wire.change.Table;

    /// The values of one row, in the order of the columns of its table.
    /// `next` gives the next one or null, and `left` says how many remain.
    pub const Values = wire.change.TupleColumns;

    /// One of them.
    pub const Value = wire.change.Value;

    /// A row as it was before a change.
    pub const OldValues = struct {
        /// The server sent the key alone, and each other column is null here, whatever it was.
        is_key: bool,
        values: Values,
    };

    pub const Begin = struct {
        committed_at: value.Timestamp,
        transaction_id: u32,
        /// For trompa alone. Where the commit starts. The place behind it can be the start of the next commit.
        internal: struct { commit: core.Position },

        /// Whether a program that has stored each change up to `last` has this transaction. The server sends it again when
        /// the program had not confirmed it, and the program then passes over it.
        pub fn is_stored(self: *const Begin, last: core.Position) bool {
            return !self.internal.commit.includes(last);
        }
    };

    /// Whether the change is of the table of `Replicated`, a type that `trompa.Replicated` made.
    pub fn of(self: *const Change, comptime Replicated: type) bool {
        return self.link_of(&Replicated.table) != null;
    }

    /// The table of an insert, an update or a delete, by the id in its `table` change.
    pub fn table_id(self: *const Change) ?u32 {
        return self.internal.table_id;
    }

    /// How many tables a truncate empties. Zero for each other change.
    pub fn truncated_count(self: *const Change) usize {
        return if (self.internal.truncated) |*truncated| truncated.table_count else 0;
    }

    /// The id of one of the tables that a truncate empties. `index` is less than `truncated_count`.
    pub fn truncated_id(self: *const Change, index: usize) u32 {
        return self.internal.truncated.?.table(index);
    }

    /// The row after an insert or an update as the server sent it. Null for each other change. A server can send another count of
    /// values than its table has columns, so the program compares the two.
    pub fn new_values(self: *const Change) ?Values {
        return if (self.internal.new) |*tuple| tuple.columns() else null;
    }

    /// The row before an update or a delete as the server sent it. Null when it sent none: the update then left the key as it was.
    pub fn old_values(self: *const Change) ?OldValues {
        const before = if (self.internal.old) |*before| before else return null;
        return .{ .is_key = before.is_key, .values = before.tuple.columns() };
    }

    /// The row after an insert or an update. Its slices are valid until the next event.
    pub fn new(self: *const Change, comptime Replicated: type) ChangeError!Replicated.Row {
        const link = try self.own_link(&Replicated.table);
        const tuple = if (self.internal.new) |*tuple| tuple else return error.NoRow;
        const whole = self.whole_row();
        const before: ?Finder = if (whole) |*row| .init(row) else null;
        return read(Replicated.Row, link.columns[link.table.key.len..], tuple, before);
    }

    /// The key of the row before the change. That of an insert is the key of the new row.
    pub fn key(self: *const Change, comptime Replicated: type) ChangeError!Replicated.Key {
        const link = try self.own_link(&Replicated.table);
        const places = link.columns[0..link.table.key.len];
        if (self.internal.old) |*before| return read(Replicated.Key, places, &before.tuple, null);
        // The server sends the old key only when it is not the new one.
        const tuple = if (self.internal.new) |*tuple| tuple else return error.NoRow;
        return read(Replicated.Key, places, tuple, null);
    }

    /// The whole row before an update or a delete. Null when the server does not send it: the table then has no
    /// `REPLICA IDENTITY FULL`.
    pub fn old(self: *const Change, comptime Replicated: type) ChangeError!?Replicated.Row {
        const link = try self.own_link(&Replicated.table);
        if (self.kind != .update and self.kind != .delete) return error.NoRow;
        const tuple = self.whole_row() orelse return null;
        return try read(Replicated.Row, link.columns[link.table.key.len..], &tuple, null);
    }

    fn whole_row(self: *const Change) ?Tuple {
        const before = self.internal.old orelse return null;
        return if (before.is_key) null else before.tuple;
    }

    fn own_link(self: *const Change, table: *const ListedTable) error{WrongTable}!*const TableLink {
        const link = self.link_of(table) orelse return error.WrongTable;
        // The places are those of the fields in the pool's list.
        const is_listed = link.table.key.ptr == table.key.ptr and link.table.row.ptr == table.row.ptr;
        return if (is_listed) link else error.WrongTable;
    }

    fn link_of(self: *const Change, table: *const ListedTable) ?*const TableLink {
        if (self.internal.truncated) |*truncated| return self.truncated_link(truncated, table);
        const link = self.internal.link orelse return null;
        return if (is_same(link.table, table)) link else null;
    }

    fn truncated_link(self: *const Change, truncated: *const Truncate, table: *const ListedTable) ?*const TableLink {
        const link = for (self.internal.links) |*link| {
            if (is_same(link.table, table)) break link;
        } else return null;
        const id = link.id orelse return null;
        for (0..truncated.table_count) |index| if (truncated.table(index) == id) return link;
        return null;
    }
};

fn is_same(one: *const ListedTable, other: *const ListedTable) bool {
    return one == other or std.mem.eql(u8, one.full_name, other.full_name);
}

/// Reads a struct whose fields are in `tuple` at `places`. A long value that the change left as it was can be in the row
/// before it.
fn read(comptime Struct: type, places: []const u16, tuple: *const Tuple, before: ?Finder) value.replicated.ReadError!Struct {
    const fields = @typeInfo(Struct).@"struct".fields;
    assert(places.len == fields.len);
    var after: Finder = .init(tuple);
    var row_before = before;
    var result: Struct = undefined;
    inline for (fields, 0..) |field, index| {
        var sent = after.take(places[index]);
        if (sent == .unchanged) if (row_before) |*finder| {
            sent = finder.take(places[index]);
        };
        @field(result, field.name) = try value.replicated.read_sent(field.type, &sent);
    }
    return result;
}

/// Finds the values of a row by their places. It goes on from the last one, because most programs name the columns in the
/// order of the table.
const Finder = struct {
    tuple: Tuple,
    columns: wire.change.TupleColumns,

    fn init(tuple: *const Tuple) Finder {
        return .{ .tuple = tuple.*, .columns = tuple.columns() };
    }

    fn take(self: *Finder, place: u16) Sent {
        assert(place < self.tuple.column_count);
        if (place < self.tuple.column_count - self.columns.left) self.columns = self.tuple.columns();
        for (self.tuple.column_count - self.columns.left..place) |_| _ = self.columns.take();
        return switch (self.columns.take()) {
            .null => .null,
            .unchanged => .unchanged,
            .text => |text| .{ .text = text },
            .binary => |bytes| .{ .binary = bytes },
        };
    }
};

// Tests.

const testing = std.testing;
const Items = value.Replicated("items", struct { id: i64 }, struct { note: value.MaybeUnchanged(?[]const u8), id: i64 });
const Others = value.Replicated("others", struct {}, struct { id: i64 });
/// The same table as `Items`, with a type that is not in the list.
const Unlisted = value.Replicated("items", struct { id: i64 }, struct { id: i64 });

const items_id: u32 = 7;
const others_id: u32 = 9;
/// The places of the key, the note and the id, in a row that begins with the id.
const items_places = [_]u16{ 0, note_place, 0 };
const note_place: u16 = 2;
const tables_count: usize = 2;
const columns_count: u16 = 3;

const Fixture = struct {
    items_places: [items_places.len]u16 = items_places,
    others_places: [1]u16 = .{0},
    links: [tables_count]TableLink = undefined,

    fn init(self: *Fixture) []const TableLink {
        self.links = .{
            .{ .table = &Items.table, .columns = &self.items_places, .id = items_id, .column_count = columns_count },
            .{ .table = &Others.table, .columns = &self.others_places, .id = others_id, .column_count = 1 },
        };
        return &self.links;
    }
};

/// The id, a column that `Items` does not name, and the note.
fn tuple_of(comptime id: u8, comptime note: []const u8) Tuple {
    return .{ .column_count = columns_count, .values = "b\x00\x00\x00\x08" ++ "\x00" ** (@sizeOf(i64) - 1) ++ [_]u8{id} ++ "n" ++ note };
}

test "an insert has a new row and a key, and no old row" {
    var fixture: Fixture = .{};
    const links = fixture.init();
    const change: Change = .{ .kind = .insert, .internal = .{ .links = links, .link = &links[0], .new = tuple_of(5, "b\x00\x00\x00\x02ab") } };
    try testing.expect(change.of(Items) and change.of(Unlisted) and !change.of(Others));
    const row = try change.new(Items);
    try testing.expectEqual(@as(i64, 5), row.id);
    try testing.expectEqualStrings("ab", row.note.value.?);
    try testing.expectEqual(@as(i64, 5), (try change.key(Items)).id);
    try testing.expectError(error.NoRow, change.old(Items));
    try testing.expectError(error.WrongTable, change.new(Others));
    try testing.expectError(error.WrongTable, change.new(Unlisted));
}

test "a long value that did not change comes from the old row, when the server sends that" {
    var fixture: Fixture = .{};
    const links = fixture.init();
    var change: Change = .{ .kind = .update, .internal = .{ .links = links, .link = &links[0], .new = tuple_of(5, "u") } };
    try testing.expectEqual(.unchanged, (try change.new(Items)).note);
    try testing.expectEqual(null, try change.old(Items));
    try testing.expectEqual(@as(i64, 5), (try change.key(Items)).id);
    // The key changed, so the server sends the old one, and no other column of the old row.
    change.internal.old = .{ .is_key = true, .tuple = tuple_of(4, "n") };
    try testing.expectEqual(@as(i64, 4), (try change.key(Items)).id);
    try testing.expectEqual(.unchanged, (try change.new(Items)).note);
    try testing.expectEqual(null, try change.old(Items));
    change.internal.old = .{ .is_key = false, .tuple = tuple_of(4, "b\x00\x00\x00\x01a") };
    try testing.expectEqualStrings("a", (try change.new(Items)).note.value.?);
    try testing.expectEqual(@as(i64, 4), (try change.old(Items)).?.id);
}

test "a delete has the key of the row, and no new row" {
    var fixture: Fixture = .{};
    const links = fixture.init();
    const change: Change = .{ .kind = .delete, .internal = .{ .links = links, .link = &links[0], .old = .{ .is_key = true, .tuple = tuple_of(4, "n") } } };
    try testing.expectEqual(@as(i64, 4), (try change.key(Items)).id);
    try testing.expectError(error.NoRow, change.new(Items));
    try testing.expectEqual(null, try change.old(Items));
}

test "a truncate is of each table that it names, and has no row" {
    var fixture: Fixture = .{};
    const links = fixture.init();
    var change: Change = .{ .kind = .truncate, .internal = .{ .links = links, .truncated = .{ .table_count = 2, .tables_left = "\x00\x00\x00\x07\x00\x00\x00\x09" } } };
    try testing.expect(change.of(Items) and change.of(Others));
    change.internal.truncated = .{ .table_count = 1, .tables_left = "\x00\x00\x00\x09" };
    try testing.expect(!change.of(Items) and change.of(Others));
    try testing.expectError(error.NoRow, change.key(Others));
    try testing.expectError(error.WrongTable, change.key(Items));
    fixture.links[1].id = null;
    try testing.expect(!change.of(Others));
}

test "a transaction that starts where the last one ended is a new one" {
    const begin: Change.Begin = .{ .committed_at = .infinity, .transaction_id = 1, .internal = .{ .commit = @enumFromInt(8) } };
    try testing.expect(begin.is_stored(@enumFromInt(9)));
    try testing.expect(!begin.is_stored(@enumFromInt(8)) and !begin.is_stored(@enumFromInt(7)));
}

test "the start and the end of a transaction are of no table" {
    const change: Change = .{ .kind = .{ .commit = @enumFromInt(8) } };
    try testing.expect(!change.of(Items));
    try testing.expectError(error.WrongTable, change.key(Items));
}
