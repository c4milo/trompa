//! A place in the log of a PostgreSQL server, which PostgreSQL calls an LSN.
const std = @import("std");

/// How far a server is in its log: each change before this place is there. A later place is a greater number. A program
/// can keep the number, or send it to another program that uses the same primary.
pub const Position = enum(u64) {
    _,

    const half_bits: u6 = @bitSizeOf(u32);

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
