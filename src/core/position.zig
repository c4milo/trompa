//! A place in the log of a PostgreSQL server, which PostgreSQL calls an LSN.
const std = @import("std");

/// How far a server is in its log: each change before this place is there. A later place is a greater number. A program
/// can keep the number, or send it to another program that uses the same primary.
pub const Position = enum(u64) {
    _,

    const half_bits: u6 = @bitSizeOf(u32);

    /// Reads the form that `format` writes, with one to eight digits on each side: `pg_lsn_in_internal` in pg_lsn.c. Null for
    /// another text.
    pub fn parse(text: []const u8) ?Position {
        const slash = std.mem.indexOfScalar(u8, text, '/') orelse return null;
        const high = parse_half(text[0..slash]) orelse return null;
        const low = parse_half(text[slash + 1 ..]) orelse return null;
        return @enumFromInt(@as(u64, high) << half_bits | low);
    }

    fn parse_half(text: []const u8) ?u32 {
        if (text.len == 0 or text.len > half_digits_max) return null;
        for (text) |byte| if (!std.ascii.isHex(byte)) return null;
        return std.fmt.parseInt(u32, text, hexadecimal_base) catch null;
    }

    const half_digits_max: usize = 8;
    const hexadecimal_base: u8 = 16;

    /// Whether a server that is here has each change before `other`.
    pub fn includes(self: Position, other: Position) bool {
        return @intFromEnum(self) >= @intFromEnum(other);
    }

    /// Writes it as PostgreSQL 18 does, such as `16/B374D848`: `pg_lsn_out` in pg_lsn.c. Each version reads this form.
    pub fn format(self: Position, writer: anytype) @TypeOf(writer.*).Error!void {
        const place = @intFromEnum(self);
        try writer.print("{X}/{X}", .{ place >> half_bits, @as(u32, @truncate(place)) });
    }
};

test "a position prints as PostgreSQL 18 writes it" {
    const position: Position = @enumFromInt(0x16_b374_d848);
    try std.testing.expectFmt("16/B374D848", "{f}", .{position});
    try std.testing.expectFmt("0/10", "{f}", .{@as(Position, @enumFromInt(16))});
    try std.testing.expect(position.includes(position));
    try std.testing.expect(position.includes(@enumFromInt(1)) and !@as(Position, @enumFromInt(1)).includes(position));
}

test "a position reads from the text of a server, and from no other" {
    try std.testing.expectEqual(@as(Position, @enumFromInt(0x16_b374_d848)), Position.parse("16/B374D848").?);
    try std.testing.expectEqual(@as(Position, @enumFromInt(std.math.maxInt(u64))), Position.parse("ffffffff/ffffffff").?);
    try std.testing.expectEqual(@as(Position, @enumFromInt(1 << 32)), Position.parse("1/0").?);
    for ([_][]const u8{ "", "/", "1", "1/", "/1", "1/2/3", "g/0", "0/+1", "0/1_0", " 0/1", "000000001/0", "0/000000001" }) |text| {
        try std.testing.expectEqual(null, Position.parse(text));
    }
}
