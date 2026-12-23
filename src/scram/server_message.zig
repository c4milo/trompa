//! Reads the two messages of the server in a SCRAM login (RFC 5802 §7). The server is not proved yet, so
//! each field is checked before its use.
const std = @import("std");
const limits = @import("limits.zig");

pub const Error = error{Malformed};

/// "server-first-message". `salt` is in base64.
pub const First = struct { nonce: []const u8, salt: []const u8, iterations: u32 };

/// "server-final-message".
pub const Final = union(enum) {
    /// The server's signature, in base64.
    signature: []const u8,
    /// The server refuses the login, and names the reason.
    failure: []const u8,
};

const separator: u8 = ',';
const decimal: u32 = 10;

/// The attributes are in a fixed order, and what follows them is an extension that the client ignores. An
/// extension that a client must know has the name `m` and comes first, so it is no nonce.
pub fn parse_first(message: []const u8) Error!First {
    if (message.len > limits.message_bytes_max) return error.Malformed;
    var attributes: Attributes = .{ .rest = message };
    const nonce = try attributes.take('r');
    const salt = try attributes.take('s');
    const iterations = try parse_count(try attributes.take('i'));
    if (nonce.len > limits.nonce_bytes_max or !is_printable(nonce)) return error.Malformed;
    return .{ .nonce = nonce, .salt = salt, .iterations = iterations };
}

pub fn parse_final(message: []const u8) Error!Final {
    if (message.len > limits.message_bytes_max) return error.Malformed;
    var attributes: Attributes = .{ .rest = message };
    if (std.mem.startsWith(u8, message, "e=")) return .{ .failure = try attributes.take('e') };
    return .{ .signature = try attributes.take('v') };
}

/// The attributes of a message that no call has taken.
const Attributes = struct {
    rest: []const u8,

    /// The value of the next attribute, whose name must be `name`.
    fn take(self: *Attributes, name: u8) Error![]const u8 {
        const start = "r=".len;
        if (self.rest.len < start or self.rest[0] != name or self.rest[1] != '=') return error.Malformed;
        const length = value_len(self.rest[start..]);
        const value = self.rest[start..][0..length];
        const after = start + length;
        self.rest = self.rest[@min(after + 1, self.rest.len)..];
        if (value.len == 0) return error.Malformed;
        return value;
    }
};

/// The length of the value at the start of `bytes`: up to the next comma, or to the end.
pub fn value_len(bytes: []const u8) usize {
    var index: usize = 0;
    while (index < bytes.len) : (index += 1) {
        if (bytes[index] == separator) return index;
    }
    return index;
}

/// "printable" of RFC 5802 §7: ASCII with no space, no control character and no comma.
pub fn is_printable(text: []const u8) bool {
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        const byte = text[index];
        if (!std.ascii.isPrint(byte) or byte == ' ' or byte == separator) return false;
    }
    return true;
}

/// "posit-number": digits, of which the first is not zero.
pub fn parse_count(text: []const u8) Error!u32 {
    var count: u32 = 0;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        const digit = std.fmt.charToDigit(text[index], decimal) catch return error.Malformed;
        const larger = std.math.mul(u32, count, decimal) catch return error.Malformed;
        count = std.math.add(u32, larger, digit) catch return error.Malformed;
        if (count == 0) return error.Malformed;
    }
    return if (count == 0) error.Malformed else count;
}

// Tests.

const testing = std.testing;

test "the first message gives the nonce, the salt and the count" {
    const first = try parse_first("r=abc%def,s=c2FsdA==,i=4096");
    try testing.expectEqualStrings("abc%def", first.nonce);
    try testing.expectEqualStrings("c2FsdA==", first.salt);
    try testing.expectEqual(4096, first.iterations);
    // An extension that is not known is ignored.
    try testing.expectEqual(4294967295, (try parse_first("r=a,s=b,i=4294967295,x=y=z,")).iterations);
}

test "a first message that breaks its form is refused" {
    const wrong = [_][]const u8{
        "",                   "r",                              "r=",
        "r=,s=b,i=1",         "r=a",                            "r=a,",
        "r=a,s=",             "r=a,s=,i=1",                     "r=a,s=b",
        "r=a,s=b,i=",         "r=a,s=b,i=0",                    "r=a,s=b,i=01",
        "r=a,s=b,i=-1",       "r=a,s=b,i=1x",                   "r=a,s=b,i=4294967296",
        "s=b,r=a,i=1",        "R=a,s=b,i=1",                    "r:a,s=b,i=1",
        "m=x,r=a,s=b,i=1",    "r=a b,s=b,i=1",                  "r=a\x00,s=b,i=1",
        "r=\xc3\xa9,s=b,i=1", "e=other-error",                  ",r=a,s=b,i=1",
        "r=a,,s=b,i=1",       "r=" ++ "a" ** 257 ++ ",s=b,i=1", "r=a,s=b,i=1," ++ "x" ** 2048,
    };
    for (wrong) |message| try testing.expectError(error.Malformed, parse_first(message));
    _ = try parse_first("r=" ++ "a" ** 256 ++ ",s=b,i=1");
}

test "the final message is a signature or a reason" {
    try testing.expectEqualStrings("c2lnbg==", (try parse_final("v=c2lnbg==")).signature);
    try testing.expectEqualStrings("c2lnbg==", (try parse_final("v=c2lnbg==,x=y")).signature);
    try testing.expectEqualStrings("invalid-proof", (try parse_final("e=invalid-proof")).failure);
    for ([_][]const u8{ "", "v", "v=", "e=", "r=a", "V=a", "v=" ++ "a" ** 2048 }) |message| {
        try testing.expectError(error.Malformed, parse_final(message));
    }
}
