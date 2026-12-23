//! One row of a result (protocol.sgml, "DataRow").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const Tag = @import("frame.zig").Tag;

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

    /// The row of a body that `parse` took before.
    pub fn of_checked(body: []const u8) Row {
        return .{ .column_count = std.mem.readInt(u16, body[0..@sizeOf(u16)], .big), .values = body[@sizeOf(u16)..] };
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
        return self.reader.value() catch unreachable;
    }
};

/// The bytes of the message at the start of `input`, when it is a row that is whole and right and that has `column_count`
/// columns. Null says that it is not, or that more of it must arrive: `frame.next` then says which. A long result is rows
/// alone, so this is what a connection asks for each of them.
pub fn whole_len(input: []const u8, body_bytes_max: usize, column_count: usize) ?usize {
    if (input.len < least_bytes or input[0] != @intFromEnum(Tag.data_row)) return null;
    const length = std.mem.readInt(i32, input[constants.tag_bytes..constants.header_bytes], .big);
    if (length < constants.length_bytes + @sizeOf(u16)) return null;
    const body_bytes = @as(usize, @intCast(length)) - constants.length_bytes;
    if (body_bytes > body_bytes_max or body_bytes > input.len - constants.header_bytes) return null;
    const body = input[constants.header_bytes..][0..body_bytes];
    const count = std.mem.readInt(u16, body[0..@sizeOf(u16)], .big);
    if (count != column_count or !values_are_whole(body[@sizeOf(u16)..], count)) return null;
    return constants.header_bytes + body_bytes;
}

/// The bytes of a row with no column.
const least_bytes: usize = constants.header_bytes + @sizeOf(u16);

/// Whether `bytes` holds `count` values and no more.
pub fn values_are_whole(bytes: []const u8, count: u16) bool {
    // The bytes that no value has taken.
    var rest = bytes;
    var left = count;
    while (left > 0) : (left -= 1) {
        if (rest.len < @sizeOf(i32)) return false;
        const length = std.mem.readInt(i32, rest[0..@sizeOf(i32)], .big);
        rest = rest[@sizeOf(i32)..];
        if (length < 0) {
            if (length != core.constants.null_length) return false;
            continue;
        }
        if (length > rest.len) return false;
        rest = rest[@intCast(length)..];
    }
    return rest.len == 0;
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

test "a row that is whole has its length, and each other start of a stream has none" {
    const row = "D\x00\x00\x00\x10\x00\x02\x00\x00\x00\x02ab\xff\xff\xff\xff";
    const body_bytes = row.len - constants.header_bytes;
    for (0..row.len) |cut| try testing.expectEqual(null, whole_len(row[0..cut], body_bytes, 2));
    try testing.expectEqual(row.len, whole_len(row ++ "D", body_bytes, 2));
    try testing.expectEqual(null, whole_len(row, body_bytes - 1, 2));
    for ([_]usize{ 1, 3 }) |columns| try testing.expectEqual(null, whole_len(row, body_bytes, columns));
    for ([_]usize{ 0, 1, constants.header_bytes + 1, row.len - 1 }) |at| {
        var changed = row.*;
        changed[at] ^= 0x80;
        try testing.expectEqual(null, whole_len(&changed, body_bytes, 2));
    }
    try testing.expectEqual(null, whole_len("D\x00\x00\x00\x05\x00\x00", body_bytes, 0));
    try testing.expectEqual(least_bytes, whole_len("D\x00\x00\x00\x06\x00\x00", body_bytes, 0));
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
