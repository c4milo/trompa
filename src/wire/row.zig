//! One row of a result (protocol.sgml, "DataRow").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");

pub const Error = core.Reader.Error;

/// A row whose every value lies in its message. `parse` checks that once, so a read of a value cannot
/// fail.
pub const Row = struct {
    column_count: u16,
    values: []const u8,

    pub fn parse(body: []const u8) Error!Row {
        var reader = core.Reader.init(body);
        const column_count = try reader.int(u16);
        const values = reader.rest();
        if (!values_are_whole(values, column_count)) return error.Malformed;
        return .{ .column_count = column_count, .values = values };
    }

    pub fn columns(self: *const Row) Columns {
        return .{ .reader = core.Reader.init(self.values), .left = self.column_count };
    }
};

/// The values of a row, from its first column to its last.
pub const Columns = struct {
    reader: core.Reader,
    left: u16,

    /// The bytes of the next value, or null for NULL. The caller takes no more values than `left`.
    pub fn take(self: *Columns) ?[]const u8 {
        assert(self.left > 0);
        self.left -= 1;
        return take_value(&self.reader) catch unreachable;
    }
};

/// Whether `bytes` holds `count` values and no more.
pub fn values_are_whole(bytes: []const u8, count: u16) bool {
    var reader = core.Reader.init(bytes);
    var left = count;
    while (left > 0) : (left -= 1) {
        _ = take_value(&reader) catch return false;
    }
    return reader.index == bytes.len;
}

/// The next value: its length, then its bytes. The length -1 is NULL, and has no bytes.
fn take_value(reader: *core.Reader) Error!?[]const u8 {
    const length = try reader.int(i32);
    if (length == constants.null_length) return null;
    if (length < 0) return error.Malformed;
    return try reader.take(@intCast(length));
}

// Tests.

const testing = std.testing;

test "a row gives each value in order, with NULL apart from an empty value" {
    const row = try Row.parse("\x00\x03\x00\x00\x00\x02ab\xff\xff\xff\xff\x00\x00\x00\x00");
    try testing.expectEqual(@as(u16, 3), row.column_count);
    var columns = row.columns();
    try testing.expectEqualStrings("ab", columns.take().?);
    try testing.expectEqual(@as(?[]const u8, null), columns.take());
    try testing.expectEqualStrings("", columns.take().?);
    try testing.expectEqual(@as(u16, 0), columns.left);
}

test "a row with no columns is a row" {
    const row = try Row.parse("\x00\x00");
    try testing.expectEqual(@as(u16, 0), row.columns().left);
}

test "a row whose values are not exactly its bytes is malformed" {
    const bodies = [_][]const u8{
        "",
        "\x00",
        "\x00\x01",
        "\x00\x01\x00\x00\x00",
        "\x00\x01\x00\x00\x00\x02a",
        "\x00\x01\x00\x00\x00\x01ab",
        "\x00\x00a",
        "\x00\x01\xff\xff\xff\xfe",
        "\x00\x01\x80\x00\x00\x00",
        "\x00\x01\x7f\xff\xff\xffa",
        "\xff\xff\xff\xff\xff\xff",
    };
    for (bodies) |body| try testing.expectError(error.Malformed, Row.parse(body));
}
