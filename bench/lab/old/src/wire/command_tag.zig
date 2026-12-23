//! What a statement did (protocol.sgml, "CommandComplete").
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");

pub const Error = core.Reader.Error;

pub const CommandTag = struct {
    /// The tag as the server sent it, such as `INSERT 0 2` or `COMMIT`.
    text: []const u8,
    /// The rows that the statement inserted, changed, deleted or gave, or 0 when the tag has no count.
    rows: u64,

    pub fn parse(body: []const u8) Error!CommandTag {
        var reader = core.Reader.init(body);
        const text = try reader.string();
        try reader.finish();
        return .{ .text = text, .rows = try last_number(text) };
    }
};

/// The last word of `text` when it is a decimal number, or else 0. Each tag with a count of rows ends
/// with it. A number that a u64 cannot hold is an error, because no server can count so many rows.
pub fn last_number(text: []const u8) Error!u64 {
    var number: u64 = 0;
    // What the next digit to the left counts, or null when that is more than a u64 holds.
    var unit: ?u64 = 1;
    var left = text.len;
    while (left > 0) : (left -= 1) {
        switch (text[left - 1]) {
            ' ' => return number,
            '0'...'9' => |digit| {
                number = try add_digit(number, unit, digit - '0');
                unit = if (unit) |count| std.math.mul(u64, count, constants.decimal_base) catch null else null;
            },
            else => return 0,
        }
    }
    return 0;
}

fn add_digit(number: u64, unit: ?u64, digit: u8) Error!u64 {
    if (digit == 0) return number;
    const part = std.math.mul(u64, unit orelse return error.Malformed, digit) catch return error.Malformed;
    return std.math.add(u64, number, part) catch return error.Malformed;
}

// Tests.

const testing = std.testing;

fn expect_rows(rows: u64, text: []const u8) !void {
    try testing.expectEqual(rows, try last_number(text));
}

test "a tag ends with its count of rows, or has none" {
    try expect_rows(2, "INSERT 0 2");
    try expect_rows(1_234_567_890, "SELECT 1234567890");
    try expect_rows(0, "UPDATE 0");
    try expect_rows(0, "COMMIT");
    try expect_rows(0, "CREATE TABLE");
    try expect_rows(0, "");
    try expect_rows(0, "7");
    try expect_rows(0, "MERGE 7x");
    try expect_rows(0, "MERGE x7");
}

test "the largest count is a number, and one more is malformed" {
    try expect_rows(std.math.maxInt(u64), "SELECT 18446744073709551615");
    try testing.expectError(error.Malformed, last_number("SELECT 18446744073709551616"));
    try testing.expectError(error.Malformed, last_number("SELECT 99999999999999999999"));
    try testing.expectError(error.Malformed, last_number("SELECT 100000000000000000000"));
    try expect_rows(7, "SELECT 0000000000000000000000007");
}

test "a tag is one string and no more" {
    const tag = try CommandTag.parse("DELETE 3\x00");
    try testing.expectEqualStrings("DELETE 3", tag.text);
    try testing.expectEqual(@as(u64, 3), tag.rows);
    for ([_][]const u8{ "", "DELETE 3", "DELETE 3\x00x" }) |body| {
        try testing.expectError(error.Malformed, CommandTag.parse(body));
    }
}
