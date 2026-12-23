//! A UUID (RFC 9562), which PostgreSQL sends as its 16 bytes.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

pub const Uuid = struct {
    bytes: [constants.uuid_bytes]u8,

    /// Reads the usual text of 36 characters, with digits of either case. PostgreSQL takes other forms
    /// too, such as one in braces, and this call refuses them.
    pub fn parse(text: []const u8) error{InvalidUuid}!Uuid {
        if (text.len != constants.uuid_text_bytes) return error.InvalidUuid;
        var uuid: Uuid = undefined;
        var at: usize = 0;
        for (&uuid.bytes, 0..) |*byte, index| {
            if (has_hyphen_before(index)) {
                if (text[at] != '-') return error.InvalidUuid;
                at += 1;
            }
            byte.* = parse_byte(text[at..][0..constants.hexadecimal_digits]) orelse return error.InvalidUuid;
            at += constants.hexadecimal_digits;
        }
        assert(at == text.len);
        return uuid;
    }

    /// Writes the usual text, in lowercase: `{f}` in a format string. The writer is the one that the caller
    /// formats into, so this file names no type of I/O.
    pub fn format(self: Uuid, writer: anytype) @TypeOf(writer.*).Error!void {
        for (self.bytes, 0..) |byte, index| {
            if (has_hyphen_before(index)) try writer.writeByte('-');
            try writer.print("{x:0>2}", .{byte});
        }
    }
};

fn has_hyphen_before(index: usize) bool {
    return std.mem.indexOfScalar(usize, &constants.uuid_hyphen_before, index) != null;
}

/// One byte from its two digits. `std.fmt.parseInt` takes a sign, so it cannot check the digits.
fn parse_byte(digits: *const [constants.hexadecimal_digits]u8) ?u8 {
    const high = std.fmt.charToDigit(digits[0], constants.hexadecimal_base) catch return null;
    const low = std.fmt.charToDigit(digits[1], constants.hexadecimal_base) catch return null;
    return high * constants.hexadecimal_base + low;
}

// Tests.

const testing = std.testing;
const example = "00112233-4455-6677-8899-aabbccddeeff";

test "a UUID reads from its text and writes it in lowercase" {
    const uuid = try Uuid.parse("00112233-4455-6677-8899-AABBccddeeff");
    try testing.expectEqualSlices(u8, "\x00\x11\x22\x33\x44\x55\x66\x77\x88\x99\xaa\xbb\xcc\xdd\xee\xff", &uuid.bytes);
    try testing.expectFmt(example, "{f}", .{uuid});
}

test "a text that is no UUID is refused" {
    const texts = [_][]const u8{
        "",
        example[0 .. example.len - 1],
        example ++ "0",
        "001122334455-6677-8899-aabbccddeeff-",
        "0011223-34455-6677-8899-aabbccddeeff",
        "+0112233-4455-6677-8899-aabbccddeeff",
        "0-112233-4455-6677-8899-aabbccddeeff",
        "g0112233-4455-6677-8899-aabbccddeeff",
        "00112233_4455-6677-8899-aabbccddeeff",
        "00112233-4455-6677-8899-aabbccddeef ",
    };
    for (texts) |text| try testing.expectError(error.InvalidUuid, Uuid.parse(text));
}
