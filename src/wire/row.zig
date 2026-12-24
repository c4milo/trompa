//! One row of a result (protocol.sgml, "DataRow").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const Tag = @import("frame.zig").Tag;

pub const Error = core.Reader.Error;

/// A row whose every value lies in its message, once `parse` or `holds_its_values` has said so. A read of a value then
/// cannot fail.
pub const Row = struct {
    column_count: u16,
    values: []const u8,

    pub fn parse(body: []const u8) Error!Row {
        if (body.len < @sizeOf(u16)) return error.Malformed;
        const row: Row = .of(body);
        return if (row.holds_its_values()) row else error.Malformed;
    }

    /// The row of a body that has its count of columns, with no look at its values.
    fn of(body: []const u8) Row {
        return .{ .column_count = std.mem.readInt(u16, body[0..@sizeOf(u16)], .big), .values = body[@sizeOf(u16)..] };
    }

    /// Whether it has as many values as it says, and no byte more.
    pub fn holds_its_values(self: *const Row) bool {
        return values_are_whole(self.values, self.column_count);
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

/// The bytes of the message at the start of `input`, when it is a row that has arrived whole. It does not look at the values.
/// Null says that it is no row, or that more of it must arrive: `frame.next` then says which. A long result is rows alone,
/// so this is what a connection asks for each of them.
pub fn whole_len(input: []const u8, body_bytes_max: usize) ?usize {
    if (input.len < least_bytes or input[0] != @intFromEnum(Tag.data_row)) return null;
    const length = std.mem.readInt(i32, input[constants.tag_bytes..constants.header_bytes], .big);
    if (length < constants.length_bytes + @sizeOf(u16)) return null;
    const body_bytes = @as(usize, @intCast(length)) - constants.length_bytes;
    if (body_bytes > body_bytes_max or body_bytes > input.len - constants.header_bytes) return null;
    return constants.header_bytes + body_bytes;
}

/// The bytes of the rows that have arrived whole, from the one at the start of `input` up to a message that is none.
pub fn whole_rows_len(input: []const u8, body_bytes_max: usize) usize {
    var rest = input;
    // Each pass takes a byte at least.
    for (0..input.len) |_| {
        rest = rest[whole_len(rest, body_bytes_max) orelse break ..];
    }
    return input.len - rest.len;
}

/// A row, and the bytes behind it.
pub const Taken = struct { row: Row, rest: []const u8 };

/// Takes the row at the start of `input`, which `whole_len` found before. Nothing has looked at its values.
pub inline fn take(input: []const u8) Taken {
    assert(input[0] == @intFromEnum(Tag.data_row));
    const length: usize = @intCast(std.mem.readInt(i32, input[constants.tag_bytes..constants.header_bytes], .big));
    const message = input[0 .. constants.tag_bytes + length];
    return .{ .row = .of(message[constants.header_bytes..]), .rest = input[message.len..] };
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
    for (0..row.len) |cut| try testing.expectEqual(null, whole_len(row[0..cut], body_bytes));
    try testing.expectEqual(row.len, whole_len(row ++ "D", body_bytes));
    try testing.expectEqual(null, whole_len(row, body_bytes - 1));
    for ([_]usize{ 0, 1 }) |at| {
        var changed = row.*;
        changed[at] ^= 0x80;
        try testing.expectEqual(null, whole_len(&changed, body_bytes));
    }
    try testing.expectEqual(null, whole_len("D\x00\x00\x00\x05\x00\x00", body_bytes));
    try testing.expectEqual(least_bytes, whole_len("D\x00\x00\x00\x06\x00\x00", body_bytes));
}

test "the rows that are whole end before a part of one, and before another message" {
    const row = "D\x00\x00\x00\x0c\x00\x01\x00\x00\x00\x02ab";
    const body_bytes = row.len - constants.header_bytes;
    for ([_][]const u8{ "", row[0 .. row.len - 1], "C\x00\x00\x00\x04" }) |behind| {
        var input: [3 * row.len]u8 = undefined;
        for (0..3) |count| {
            const start = count * row.len;
            for (0..count) |index| @memcpy(input[index * row.len ..][0..row.len], row);
            @memcpy(input[start..][0..behind.len], behind);
            try testing.expectEqual(start, whole_rows_len(input[0 .. start + behind.len], body_bytes));
        }
    }
}

test "a row that is taken has its values and no more, and says whether they are right" {
    const row = "D\x00\x00\x00\x10\x00\x02\x00\x00\x00\x02ab\xff\xff\xff\xff";
    const taken = take(row ++ "rest");
    try testing.expectEqual(2, taken.row.column_count);
    try testing.expectEqualStrings("\x00\x00\x00\x02ab\xff\xff\xff\xff", taken.row.values);
    try testing.expectEqualStrings("rest", taken.rest);
    try testing.expect(taken.row.holds_its_values());
    for ([_]usize{ constants.header_bytes + 1, row.len - 1 }) |at| {
        var changed = row.*;
        changed[at] ^= 0x01;
        try testing.expect(!take(&changed).row.holds_its_values());
    }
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
