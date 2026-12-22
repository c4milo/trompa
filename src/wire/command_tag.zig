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
    // The number that the current word spells so far, or null when it is not a number.
    var number: ?u64 = null;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        number = switch (text[index]) {
            ' ' => 0,
            '0'...'9' => |digit| if (number) |before| try append_digit(before, digit - '0') else null,
            else => null,
        };
    }
    return number orelse 0;
}

fn append_digit(before: u64, digit: u8) Error!u64 {
    const moved = std.math.mul(u64, before, constants.decimal_base) catch return error.Malformed;
    return std.math.add(u64, moved, digit) catch return error.Malformed;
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
}

test "a tag is one string and no more" {
    const tag = try CommandTag.parse("DELETE 3\x00");
    try testing.expectEqualStrings("DELETE 3", tag.text);
    try testing.expectEqual(@as(u64, 3), tag.rows);
    for ([_][]const u8{ "", "DELETE 3", "DELETE 3\x00x" }) |body| {
        try testing.expectError(error.Malformed, CommandTag.parse(body));
    }
}
