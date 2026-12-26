//! The changes that a server decodes from its log: the messages of the plugin `pgoutput`, version 1
//! (docs/specs/protocol.sgml, "Logical Replication Message Formats"). Later versions add transactions that are still
//! open, and trompa does not ask for them.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const Position = core.Position;

pub const Error = core.Reader.Error;

pub const Change = union(enum) {
    begin: Begin,
    commit: Commit,
    /// Another server made the changes that come next. Only its name is told, and nothing reads it.
    origin,
    table: Table,
    /// The name of a type that PostgreSQL does not bring along. Its id is in the columns of a table, too.
    type_name,
    insert: Insert,
    update: Update,
    delete: Delete,
    truncate: Truncate,

    pub fn parse(bytes: []const u8) Error!Change {
        var reader = core.Reader.init(bytes);
        return switch (try reader.int(u8)) {
            'B' => .{ .begin = try .parse(&reader) },
            'C' => .{ .commit = try .parse(&reader) },
            'O' => skip(&reader, @sizeOf(u64), 1, .origin),
            'R' => .{ .table = try .parse(&reader) },
            'Y' => skip(&reader, constants.type_id_bytes, type_strings, .type_name),
            'I' => .{ .insert = try .parse(&reader) },
            'U' => .{ .update = try .parse(&reader) },
            'D' => .{ .delete = try .parse(&reader) },
            'T' => .{ .truncate = try .parse(&reader) },
            else => error.Malformed,
        };
    }

    /// The schema of a type, and its name.
    const type_strings: usize = 2;

    /// A message of a number and some strings, which nothing reads.
    fn skip(reader: *core.Reader, number_bytes: usize, comptime strings: usize, change: Change) Error!Change {
        _ = try reader.take(number_bytes);
        for (0..strings) |_| _ = try reader.string();
        try reader.finish();
        return change;
    }
};

pub const Begin = struct {
    /// Where the commit of the transaction is.
    commit: Position,
    /// Microseconds since 2000-01-01.
    committed_at_us: i64,
    transaction_id: u32,

    fn parse(reader: *core.Reader) Error!Begin {
        const begin: Begin = .{
            .commit = @enumFromInt(try reader.int(u64)),
            .committed_at_us = try reader.int(i64),
            .transaction_id = try reader.int(u32),
        };
        try reader.finish();
        return begin;
    }
};

pub const Commit = struct {
    commit: Position,
    /// The place behind the transaction. A client that has stored the transaction confirms this one.
    end: Position,

    fn parse(reader: *core.Reader) Error!Commit {
        const flags = try reader.int(u8);
        const commit: Position = @enumFromInt(try reader.int(u64));
        const end: Position = @enumFromInt(try reader.int(u64));
        _ = try reader.take(@sizeOf(i64));
        try reader.finish();
        if (flags != 0 or commit.includes(end)) return error.Malformed;
        return .{ .commit = commit, .end = end };
    }
};

/// "Relation": what a table is. It comes before the first change of the table, and again after the table changed.
pub const Table = struct {
    id: u32,
    /// Empty for `pg_catalog`.
    schema: []const u8,
    name: []const u8,
    identity: Identity,
    column_count: u16,
    columns_left: []const u8,

    /// Which columns the server sends of a row that was changed or deleted (`REPLICA IDENTITY`).
    pub const Identity = enum(u8) {
        primary_key = 'd',
        nothing = 'n',
        whole_row = 'f',
        index = 'i',
    };

    fn parse(reader: *core.Reader) Error!Table {
        const table: Table = .{
            .id = try reader.int(u32),
            .schema = try reader.string(),
            .name = try reader.string(),
            .identity = std.enums.fromInt(Identity, try reader.int(u8)) orelse return error.Malformed,
            .column_count = try reader.int(u16),
            .columns_left = reader.rest(),
        };
        return if (table_columns_are_whole(table.columns_left, table.column_count)) table else error.Malformed;
    }

    /// The columns, in the order of the values of a row.
    pub fn columns(self: *const Table) TableColumns {
        return .{ .reader = core.Reader.init(self.columns_left), .left = self.column_count };
    }
};

pub const TableColumns = struct {
    reader: core.Reader,
    left: u16,

    /// The next column, or null at the end.
    pub fn next(self: *TableColumns) ?TableColumn {
        return if (self.left == 0) null else self.take();
    }

    /// The caller takes no more columns than `left`.
    pub fn take(self: *TableColumns) TableColumn {
        assert(self.left > 0);
        self.left -= 1;
        return take_table_column(&self.reader) catch unreachable;
    }
};

/// Whether `bytes` describes `count` columns and no more.
pub fn table_columns_are_whole(bytes: []const u8, count: u16) bool {
    var reader = core.Reader.init(bytes);
    var left = count;
    while (left > 0) : (left -= 1) {
        _ = take_table_column(&reader) catch return false;
    }
    return reader.left.len == 0;
}

fn take_table_column(reader: *core.Reader) Error!TableColumn {
    const flags = try reader.int(u8);
    const name = try reader.string();
    const type_id = try reader.int(u32);
    const type_modifier: i32 = @bitCast(try reader.int(u32));
    if (flags > key_flag) return error.Malformed;
    return .{ .name = name, .type_id = type_id, .type_modifier = type_modifier, .is_key = flags == key_flag };
}

const key_flag: u8 = 1;

pub const TableColumn = struct {
    name: []const u8,
    type_id: u32,
    /// What the type says of its values, such as the length of a varchar: `atttypmod` of PostgreSQL's catalog `pg_attribute`. -1 when
    /// it says nothing.
    type_modifier: i32,
    /// It is one of those that say which row a change is about.
    is_key: bool,
};

pub const Insert = struct {
    table: u32,
    new: Tuple,

    fn parse(reader: *core.Reader) Error!Insert {
        const table = try reader.int(u32);
        if (try reader.int(u8) != new_tag) return error.Malformed;
        const new = try Tuple.parse(reader);
        try reader.finish();
        return .{ .table = table, .new = new };
    }
};

/// What the server sends of a row as it was.
pub const Old = struct {
    /// Only the columns of the key have values. The others are NULL.
    is_key: bool,
    tuple: Tuple,

    fn parse(reader: *core.Reader, tag: u8) Error!Old {
        if (tag != key_tag and tag != old_tag) return error.Malformed;
        return .{ .is_key = tag == key_tag, .tuple = try .parse(reader) };
    }
};

pub const Update = struct {
    table: u32,
    /// Null when the key did not change.
    old: ?Old,
    new: Tuple,

    fn parse(reader: *core.Reader) Error!Update {
        const table = try reader.int(u32);
        const first = try reader.int(u8);
        const old: ?Old = if (first == new_tag) null else try .parse(reader, first);
        if (old != null and try reader.int(u8) != new_tag) return error.Malformed;
        const new = try Tuple.parse(reader);
        try reader.finish();
        return .{ .table = table, .old = old, .new = new };
    }
};

pub const Delete = struct {
    table: u32,
    old: Old,

    fn parse(reader: *core.Reader) Error!Delete {
        const table = try reader.int(u32);
        const old = try Old.parse(reader, try reader.int(u8));
        try reader.finish();
        return .{ .table = table, .old = old };
    }
};

pub const Truncate = struct {
    table_count: u32,
    tables_left: []const u8,

    fn parse(reader: *core.Reader) Error!Truncate {
        const table_count = try reader.int(u32);
        const options = try reader.int(u8);
        const tables_left = reader.rest();
        if (options > options_max or tables_left.len % constants.type_id_bytes != 0) return error.Malformed;
        if (tables_left.len / constants.type_id_bytes != table_count) return error.Malformed;
        return .{ .table_count = table_count, .tables_left = tables_left };
    }

    pub fn table(self: *const Truncate, index: usize) u32 {
        assert(index < self.table_count);
        return std.mem.readInt(u32, self.tables_left[index * constants.type_id_bytes ..][0..constants.type_id_bytes], .big);
    }

    /// CASCADE is 1, and RESTART IDENTITY is 2.
    const options_max: u8 = 3;
};

/// The values of a row, whose every value lies in its message.
pub const Tuple = struct {
    column_count: u16,
    values: []const u8,

    fn parse(reader: *core.Reader) Error!Tuple {
        const column_count = try reader.int(u16);
        const values_len = tuple_len(reader.rest(), column_count) orelse return error.Malformed;
        return .{ .column_count = column_count, .values = try reader.take(values_len) };
    }

    pub fn columns(self: *const Tuple) TupleColumns {
        return .{ .reader = core.Reader.init(self.values), .left = self.column_count };
    }
};

pub const Value = union(enum) {
    null,
    /// A long value that the change left as it was. The server does not have it at hand.
    unchanged,
    text: []const u8,
    binary: []const u8,
};

pub const TupleColumns = struct {
    reader: core.Reader,
    left: u16,

    /// The next value, or null at the end.
    pub fn next(self: *TupleColumns) ?Value {
        return if (self.left == 0) null else self.take();
    }

    /// The caller takes no more values than `left`.
    pub fn take(self: *TupleColumns) Value {
        assert(self.left > 0);
        self.left -= 1;
        return take_value(&self.reader) catch unreachable;
    }
};

/// The bytes of the `count` values at the start of `bytes`, or null when they are not all there.
pub fn tuple_len(bytes: []const u8, count: u16) ?usize {
    var reader = core.Reader.init(bytes);
    var left = count;
    while (left > 0) : (left -= 1) {
        _ = take_value(&reader) catch return null;
    }
    return bytes.len - reader.left.len;
}

fn take_value(reader: *core.Reader) Error!Value {
    return switch (try reader.int(u8)) {
        'n' => .null,
        'u' => .unchanged,
        't' => .{ .text = try take_bytes(reader) },
        'b' => .{ .binary = try take_bytes(reader) },
        else => error.Malformed,
    };
}

fn take_bytes(reader: *core.Reader) Error![]const u8 {
    const count = std.math.cast(usize, try reader.int(i32)) orelse return error.Malformed;
    return reader.take(count);
}

const key_tag: u8 = 'K';
const old_tag: u8 = 'O';
const new_tag: u8 = 'N';

// Tests.

const testing = std.testing;
const recorded = @import("recorded_changes.zig");
const replication = @import("replication.zig");

fn parse_recorded(body: []const u8) !Change {
    return .parse((try replication.FromServer.parse(body)).log_data.data);
}

/// Checks each value of a tuple. Null stands for NULL.
fn expect_values(expected: []const Value, tuple: *const Tuple) !void {
    try testing.expectEqual(expected.len, tuple.column_count);
    var columns = tuple.columns();
    for (expected) |value| try testing.expectEqualDeep(value, columns.take());
    try testing.expectEqual(0, columns.reader.rest().len);
}

fn int8(comptime number: u8) Value {
    // A constant of the program, and not a value on the stack of this function.
    const bytes = comptime std.mem.toBytes(std.mem.nativeToBig(u64, number));
    return .{ .binary = &bytes };
}

test "a transaction says where it begins and where it ends" {
    const begin = (try parse_recorded(recorded.begin)).begin;
    const commit = (try parse_recorded(recorded.commit)).commit;
    try testing.expectEqual(begin.commit, commit.commit);
    try testing.expect(commit.end.includes(commit.commit) and commit.end != commit.commit);
    try testing.expect(begin.transaction_id > 0 and begin.committed_at_us > 0);
    // The end of a transaction is never before its commit.
    try testing.expectError(error.Malformed, Change.parse("C\x00" ++ "\x00" ** 7 ++ "\x09" ++ "\x00" ** 7 ++ "\x09" ++ "\x00" ** 8));
    try testing.expectError(error.Malformed, Change.parse("C\x01" ++ "\x00" ** 7 ++ "\x08" ++ "\x00" ** 7 ++ "\x09" ++ "\x00" ** 8));
}

test "a table has a name and its columns" {
    const table = (try parse_recorded(recorded.table)).table;
    try testing.expectEqualStrings("shop", table.schema);
    try testing.expectEqualStrings("items", table.name);
    try testing.expectEqual(.primary_key, table.identity);
    try testing.expectEqual(4, table.column_count);
    var columns = table.columns();
    try testing.expectEqualDeep(TableColumn{ .name = "id", .type_id = 20, .type_modifier = -1, .is_key = true }, columns.take());
    try testing.expectEqualDeep(TableColumn{ .name = "name", .type_id = 25, .type_modifier = -1, .is_key = false }, columns.take());
    try testing.expectEqual(.whole_row, (try parse_recorded(recorded.table_without_a_key)).table.identity);
    try testing.expectEqual(.type_name, try parse_recorded(recorded.type_name));
}

test "a change has the row as it is, and what is left of the row as it was" {
    const table = (try parse_recorded(recorded.table)).table.id;
    const insert = (try parse_recorded(recorded.insert)).insert;
    try testing.expectEqual(table, insert.table);
    try expect_values(&.{ int8(1), .{ .binary = "first" }, .null, .{ .binary = "blue" } }, &insert.new);

    const unchanged = (try parse_recorded(recorded.update_with_an_unchanged_value)).update;
    try testing.expectEqual(null, unchanged.old);
    try expect_values(&.{ int8(2), .{ .binary = "second" }, .unchanged, .null }, &unchanged.new);

    const moved = (try parse_recorded(recorded.update_of_the_key)).update;
    try testing.expect(moved.old.?.is_key);
    try expect_values(&.{ int8(1), .null, .null, .null }, &moved.old.?.tuple);
    try expect_values(&.{ int8(3), .{ .binary = "first" }, .null, .{ .binary = "blue" } }, &moved.new);

    const whole = (try parse_recorded(recorded.update_of_a_whole_row)).update;
    try testing.expect(!whole.old.?.is_key);
    try expect_values(&.{ .{ .binary = "\x00\x00\x00\x07" }, .{ .binary = "seven" } }, &whole.old.?.tuple);

    const deleted = (try parse_recorded(recorded.delete_by_key)).delete;
    try testing.expect(deleted.old.is_key and deleted.table == table);
    try expect_values(&.{ int8(3), .null, .null, .null }, &deleted.old.tuple);
    try testing.expect(!(try parse_recorded(recorded.delete_of_a_whole_row)).delete.old.is_key);
}

test "a value can come as text" {
    const insert = (try Change.parse("I\x00\x00\x40\x07N\x00\x02t\x00\x00\x00\x0212t\x00\x00\x00\x00")).insert;
    try expect_values(&.{ .{ .text = "12" }, .{ .text = "" } }, &insert.new);
}

test "a column of a table has the length that its type names" {
    // A `varchar(10)`: its number in the catalog, and the length with the four bytes of the header of a value.
    var reader = core.Reader.init("\x00code\x00" ++ "\x00\x00\x04\x13" ++ "\x00\x00\x00\x0e");
    const column = try take_table_column(&reader);
    try testing.expectEqualDeep(TableColumn{ .name = "code", .type_id = 1043, .type_modifier = 14, .is_key = false }, column);
}

test "a truncate names each table" {
    const truncate = (try parse_recorded(recorded.truncate)).truncate;
    try testing.expectEqual(2, truncate.table_count);
    try testing.expectEqual((try parse_recorded(recorded.table)).table.id, truncate.table(0));
    try testing.expectEqual((try parse_recorded(recorded.table_without_a_key)).table.id, truncate.table(1));
    for ([_][]const u8{ "T\x00\x00\x00\x02\x00\x00\x00\x00\x01", "T\x00\x00\x00\x01\x04\x00\x00\x00\x01", "T\x00\x00\x00\x01\x00\x00\x00\x01" }) |bytes| {
        try testing.expectError(error.Malformed, Change.parse(bytes));
    }
}

test "a change that is cut anywhere, or that has a byte more, is refused" {
    const all = [_][]const u8{
        recorded.begin,         recorded.commit,                         recorded.type_name, recorded.table,
        recorded.insert,        recorded.update_with_an_unchanged_value, recorded.truncate,  recorded.update_of_the_key,
        recorded.delete_by_key, recorded.update_of_a_whole_row,
    };
    var longer: [256]u8 = @splat(0);
    for (all) |body| {
        const change = (try replication.FromServer.parse(body)).log_data.data;
        for (0..change.len) |len| try testing.expectError(error.Malformed, Change.parse(change[0..len]));
        @memcpy(longer[0..change.len], change);
        try testing.expectError(error.Malformed, Change.parse(longer[0 .. change.len + 1]));
    }
}

test "a message that trompa does not ask for, or one that breaks its format, is refused" {
    const row = "\x00\x00\x40\x07";
    for ([_][]const u8{
        "M\x00", // a message of a program
        "S\x00", // the start of an open transaction
        "I" ++ row ++ "K\x00\x01n",
        "I" ++ row ++ "N\x00\x01x",
        "I" ++ row ++ "N\x00\x01t\xff\xff\xff\xff",
        "U" ++ row ++ "X\x00\x01n" ++ "N\x00\x01n",
        "U" ++ row ++ "K\x00\x01n" ++ "O\x00\x01n",
        "D" ++ row ++ "N\x00\x01n",
        "R" ++ row ++ "s\x00t\x00x\x00\x00",
        "R" ++ row ++ "s\x00t\x00d\x00\x01\x02c\x00\x00\x00\x00\x14\xff\xff\xff\xff",
    }) |bytes| try testing.expectError(error.Malformed, Change.parse(bytes));
}

test "an origin is read past" {
    try testing.expectEqual(.origin, try Change.parse("O" ++ "\x00" ** 8 ++ "other\x00"));
    try testing.expectError(error.Malformed, Change.parse("O" ++ "\x00" ** 8 ++ "other"));
}
