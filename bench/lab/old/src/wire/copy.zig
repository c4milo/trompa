//! The start of a COPY (protocol.sgml, "CopyInResponse", "CopyOutResponse" and "CopyBothResponse"), and the
//! binary format of its data (docs/specs/copy.sgml, "Binary Format").
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const Format = @import("description.zig").Format;

pub const Error = core.Reader.Error;

/// The format of each column is in the message too. Nothing reads it, so `parse` checks its length alone.
pub const CopyStart = struct {
    /// The format of the whole stream.
    format: Format,
    column_count: u16,

    pub fn parse(body: []const u8) Error!CopyStart {
        var reader = core.Reader.init(body);
        const format = try Format.from_int(try reader.int(u8));
        const column_count = try reader.int(u16);
        _ = try reader.take(column_count * constants.format_bytes);
        try reader.finish();
        return .{ .format = format, .column_count = column_count };
    }
};

/// What the data starts with: the signature, no flags, and no bytes of an extension.
pub const binary_header = "PGCOPY\n\xff\r\n\x00" ++ "\x00\x00\x00\x00" ++ "\x00\x00\x00\x00";
/// What stands behind the last row, in place of the count of its fields.
pub const binary_trailer = "\xff\xff";

// Tests.

const testing = std.testing;

test "the start of a copy holds a format for each column" {
    const start = try CopyStart.parse("\x01\x00\x02\x00\x01\x00\x01");
    try testing.expectEqual(Format.binary, start.format);
    try testing.expectEqual(@as(u16, 2), start.column_count);
    for ([_][]const u8{ "", "\x00\x00", "\x02\x00\x00", "\x00\x00\x01\x00", "\x00\x00\x00\x00" }) |body| {
        try testing.expectError(error.Malformed, CopyStart.parse(body));
    }
}
