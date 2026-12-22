//! The types of a statement: its parameters and its columns (protocol.sgml, "ParameterDescription" and
//! "RowDescription").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");

pub const Error = core.Reader.Error;

/// How the bytes of a value are written.
pub const Format = enum(u16) {
    text = 0,
    binary = 1,

    pub fn read(reader: *core.Reader) Error!Format {
        return from_int(try reader.int(u16));
    }

    pub fn from_int(number: u16) Error!Format {
        return switch (number) {
            @intFromEnum(Format.text) => .text,
            @intFromEnum(Format.binary) => .binary,
            else => error.Malformed,
        };
    }
};

pub const ParameterDescription = struct {
    /// The type ids, each an Int32.
    type_ids: []const u8,

    pub fn parse(body: []const u8) Error!ParameterDescription {
        var reader = core.Reader.init(body);
        const parameter_count = try reader.int(u16);
        const type_ids = try reader.take(parameter_count * constants.type_id_bytes);
        try reader.finish();
        return .{ .type_ids = type_ids };
    }

    pub fn count(self: *const ParameterDescription) u16 {
        assert(self.type_ids.len % constants.type_id_bytes == 0);
        return @intCast(@divExact(self.type_ids.len, constants.type_id_bytes));
    }

    /// The id in `pg_type` of the type of the parameter `index`, where `$1` has the index 0.
    pub fn type_id(self: *const ParameterDescription, index: u16) u32 {
        assert(index < self.count());
        const start = index * constants.type_id_bytes;
        return std.mem.readInt(u32, self.type_ids[start..][0..constants.type_id_bytes], .big);
    }
};

/// One column of a result.
pub const Column = struct {
    name: []const u8,
    /// The table and the number of the column there, or 0 when the column is no column of a table.
    table_id: u32,
    table_column: u16,
    /// The id of the type in `pg_type`.
    type_id: u32,
    /// The bytes of each value, or a negative number when they vary.
    type_bytes: i16,
    /// What the type makes of it, such as the length of a `varchar`.
    type_modifier: i32,
    format: Format,
};

/// A description whose every column lies in its message. `parse` checks that once, so a read of a
/// column cannot fail.
pub const RowDescription = struct {
    column_count: u16,
    bytes: []const u8,

    pub fn parse(body: []const u8) Error!RowDescription {
        var reader = core.Reader.init(body);
        const column_count = try reader.int(u16);
        const bytes = reader.rest();
        if (!columns_are_whole(bytes, column_count)) return error.Malformed;
        return .{ .column_count = column_count, .bytes = bytes };
    }

    pub fn columns(self: *const RowDescription) Columns {
        return .{ .reader = core.Reader.init(self.bytes), .left = self.column_count };
    }
};

pub const Columns = struct {
    reader: core.Reader,
    left: u16,

    /// The next column. The caller takes no more columns than `left`.
    pub fn take(self: *Columns) Column {
        assert(self.left > 0);
        self.left -= 1;
        return take_column(&self.reader) catch unreachable;
    }
};

/// Whether `bytes` describes `count` columns and no more.
pub fn columns_are_whole(bytes: []const u8, count: u16) bool {
    var reader = core.Reader.init(bytes);
    var left = count;
    while (left > 0) : (left -= 1) {
        _ = take_column(&reader) catch return false;
    }
    return reader.index == bytes.len;
}

fn take_column(reader: *core.Reader) Error!Column {
    return .{
        .name = try reader.string(),
        .table_id = try reader.int(u32),
        .table_column = try reader.int(u16),
        .type_id = try reader.int(u32),
        .type_bytes = try reader.int(i16),
        .type_modifier = try reader.int(i32),
        .format = try Format.read(reader),
    };
}

// Tests.

const testing = std.testing;
const id_column = "id\x00\x00\x00\x40\x01\x00\x01\x00\x00\x00\x14\x00\x08\xff\xff\xff\xff\x00\x01";

test "a description of parameters gives each type by its index" {
    const description = try ParameterDescription.parse("\x00\x02\x00\x00\x00\x14\x00\x00\x00\x19");
    try testing.expectEqual(@as(u16, 2), description.count());
    try testing.expectEqual(@as(u32, 20), description.type_id(0));
    try testing.expectEqual(@as(u32, 25), description.type_id(1));
    try testing.expectEqual(@as(u16, 0), (try ParameterDescription.parse("\x00\x00")).count());
    for ([_][]const u8{ "", "\x00\x01", "\x00\x01\x00\x00\x00", "\x00\x00\x00", "\xff\xff\x00\x00\x00\x14" }) |body| {
        try testing.expectError(error.Malformed, ParameterDescription.parse(body));
    }
}

test "a description of a row gives each part of a column" {
    const description = try RowDescription.parse("\x00\x02" ++ id_column ++ "\x00" ++ id_column[3..]);
    var columns = description.columns();
    const first = columns.take();
    try testing.expectEqualDeep(Column{
        .name = "id",
        .table_id = 0x4001,
        .table_column = 1,
        .type_id = 20,
        .type_bytes = 8,
        .type_modifier = -1,
        .format = .binary,
    }, first);
    try testing.expectEqualStrings("", columns.take().name);
    try testing.expectEqual(@as(u16, 0), columns.left);
}

test "a description that is not exactly its columns is malformed" {
    const bodies = [_][]const u8{
        "\x00",
        "\x00\x01",
        "\x00\x02" ++ id_column,
        "\x00\x01" ++ id_column ++ "x",
        "\x00\x01" ++ id_column[0 .. id_column.len - 1],
        "\x00\x01" ++ id_column[0 .. id_column.len - 1] ++ "\x02",
        "\x00\x01id",
    };
    for (bodies) |body| try testing.expectError(error.Malformed, RowDescription.parse(body));
}
