//! A program that knows no table when it compiles: it learns them from the server, and reads each row as texts. It keeps the
//! same copy as the one of `replication_fixtures.zig`.
const std = @import("std");
const connection = @import("connection");
const limits = @import("limits.zig");
const fixtures = @import("replication_fixtures.zig");
const Change = connection.Change;
const Copy = fixtures.Copy;
const Text = fixtures.Text;
const expect = fixtures.expect;

const Column = enum { id, name, text };
const Described = struct {
    id: u32,
    kind: enum { items, tags },
    column_count: usize,
    places: std.EnumArray(Column, ?usize) = .initFill(null),
};

/// What the server said of its tables in this session.
pub const DescribedTables = struct {
    list: [limits.described_tables_max]Described = undefined,
    count: usize = 0,

    pub fn learn(self: *DescribedTables, table: *const Change.Table) !void {
        var described: Described = .{
            .id = table.id,
            .kind = if (std.mem.eql(u8, table.schema, "shop") and std.mem.eql(u8, table.name, "items")) .items else .tags,
            .column_count = table.column_count,
        };
        if (described.kind == .tags) try expect(std.mem.eql(u8, table.schema, "public") and std.mem.eql(u8, table.name, "tags"));
        try expect(table.identity == if (described.kind == .tags) Change.Table.Identity.whole_row else .primary_key);
        var columns = table.columns();
        for (0..described.column_count) |place| {
            const column = columns.next() orelse return error.NoColumn;
            if (std.meta.stringToEnum(Column, column.name)) |known| described.places.set(known, place);
        }
        try expect(columns.next() == null and self.count < self.list.len);
        self.list[self.count] = described;
        self.count += 1;
    }

    fn find(self: *const DescribedTables, id: u32) error{UnknownTable}!*const Described {
        return for (self.list[0..self.count]) |*described| {
            if (described.id == id) break described;
        } else error.UnknownTable;
    }

    /// Makes the change in `copy`.
    pub fn apply(self: *const DescribedTables, copy: *Copy, change: *const Change) !void {
        try expect((change.kind == .truncate) == (change.truncated_count() > 0));
        if (change.kind == .truncate) return self.empty(copy, change);
        const table = try self.find(change.table_id() orelse return error.UnknownTable);
        const before = change.old_values();
        const after = change.new_values();
        try expect((after == null) == (change.kind == .delete));
        if (before) |*old| try expect(old.is_key == (table.kind == .items));
        const key = try number_of(table, if (before) |*old| old.values else after.?);
        switch (table.kind) {
            .items => try apply_item(copy, table, key, after),
            .tags => try apply_tag(copy, table, key, before, after),
        }
    }

    fn empty(self: *const DescribedTables, copy: *Copy, change: *const Change) !void {
        try expect(change.table_id() == null);
        for (0..change.truncated_count()) |index| switch ((try self.find(change.truncated_id(index))).kind) {
            .items => copy.items = @splat(null),
            .tags => copy.tags = @splat(null),
        };
    }
};

fn apply_item(copy: *Copy, table: *const Described, key: usize, after: ?Change.Values) !void {
    const last = copy.items[key];
    copy.items[key] = null;
    const row = after orelse return;
    const name = try text_of(try value_of(table, row, .name)) orelse return error.UnexpectedNull;
    const long = try long_of(try value_of(table, row, .text), if (last) |item| item.text else null);
    copy.items[try number_of(table, row)] = .{ .name = try .of(name), .text = long };
}

/// The server sends the whole row before the change, so a long value that did not change is there.
fn apply_tag(copy: *Copy, table: *const Described, key: usize, before: ?Change.OldValues, after: ?Change.Values) !void {
    const last = if (before) |*old| try long_of(try value_of(table, old.values, .text), null) else null;
    copy.tags[key] = null;
    const row = after orelse return;
    copy.tags[try number_of(table, row)] = try long_of(try value_of(table, row, .text), last) orelse return error.UnexpectedNull;
}

fn value_of(table: *const Described, row: Change.Values, column: Column) !Change.Value {
    try expect(row.left == table.column_count);
    const place = table.places.get(column) orelse return error.NoColumn;
    var values = row;
    for (0..place) |_| _ = values.next();
    return values.next() orelse error.NoColumn;
}

fn number_of(table: *const Described, row: Change.Values) !usize {
    const text = try text_of(try value_of(table, row, .id)) orelse return error.UnexpectedNull;
    return fixtures.place_of(try std.fmt.parseInt(i64, text, 0));
}

fn text_of(value: Change.Value) !?[]const u8 {
    return switch (value) {
        .null => null,
        .text => |text| text,
        .unchanged, .binary => error.UnexpectedForm,
    };
}

/// A long value that did not change is the last one.
fn long_of(value: Change.Value, last: ?Text) !?Text {
    if (value == .unchanged) return last;
    return if (try text_of(value)) |text| try .of(text) else null;
}
