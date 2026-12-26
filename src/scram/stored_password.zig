//! The text that PostgreSQL stores for a password, which its documentation calls a "SCRAM secret" (catalogs.sgml,
//! "pg_authid"): `SCRAM-SHA-256$<iterations>:<salt>$<StoredKey>:<ServerKey>`. `CREATE ROLE` and `ALTER ROLE` take it in
//! place of the password. So a program that makes a role sends no password to the server, or to the server's log.
const std = @import("std");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const exchange = @import("exchange.zig");
const hmac = @import("hmac.zig");
const Keys = @import("keys.zig").Keys;
const limits = @import("limits.zig");
const Context = stdx.crypto.Context;
const Digest = hmac.Digest;
const scram = stdx.crypto.scram;
const base64_len = scram.base64_len;

/// The caller draws it for each password, from a source of secure random bytes.
pub const Salt = [constants.stored_salt_bytes]u8;

pub const text_bytes_max = limits.stored_password_bytes_max;

pub const Error = error{
    /// It has a character that is not printable ASCII (docs/design.md §16, ruling 4).
    PasswordNotAscii,
    PasswordTooLong,
    /// PostgreSQL has no empty password: `PASSWORD ''` takes the password away (user.c, `CreateRole`).
    PasswordEmpty,
    /// Under what RFC 7677 §4 asks for, or over what trompa itself takes from a server by default.
    IterationsOutOfRange,
};

pub const Options = struct {
    salt: *const Salt,
    /// The work of one login, and of one guess of someone who has the text. The default is the server's own.
    iterations: u32 = constants.iterations_min_default,
};

/// Writes the text of `password`. It takes about 1 us for each iteration, on the thread of the caller.
pub fn write(crypto: Context, buffer: *[text_bytes_max]u8, password: []const u8, options: Options) Error![]const u8 {
    if (options.iterations < constants.iterations_min_default or options.iterations > constants.iterations_max_default) return error.IterationsOutOfRange;
    if (password.len == 0) return error.PasswordEmpty;
    try exchange.check_password(password);
    var salted: Digest = undefined;
    defer hmac.wipe(&salted);
    // It refuses a count of zero, an output of more than one digest and a description of another CPU.
    crypto.scram.pbkdf2_hmac_sha256(&salted, &.{ .password = password, .salt = options.salt, .iteration_count = options.iterations }) catch unreachable;
    var keys: Keys = .from_salted(crypto, &salted);
    defer hmac.wipe(&keys);
    return write_keys(crypto, buffer, &keys, options);
}

/// The order is that of `scram_build_secret` in PostgreSQL's src/common/scram-common.c.
fn write_keys(crypto: Context, buffer: *[text_bytes_max]u8, keys: *const Keys, options: Options) []const u8 {
    // The server keeps the hash of the client's key, so its text lets nobody log in (RFC 5802 §3, StoredKey).
    var stored: Digest = undefined;
    hmac.sha256(crypto, &stored, &keys.client);
    var salt_text: [base64_len(constants.stored_salt_bytes)]u8 = undefined;
    var stored_text: [base64_len(constants.digest_bytes)]u8 = undefined;
    var server_text: [base64_len(constants.digest_bytes)]u8 = undefined;
    // Each buffer has the size of its text, and `buffer` that of the longest text.
    return std.fmt.bufPrint(buffer, constants.stored_scheme ++ "{d}:{s}${s}:{s}", .{
        options.iterations,
        scram.base64_encode(&salt_text, options.salt) catch unreachable,
        scram.base64_encode(&stored_text, &stored) catch unreachable,
        scram.base64_encode(&server_text, &keys.server) catch unreachable,
    }) catch unreachable;
}

// Tests.

const testing = std.testing;
const test_support = @import("test_support.zig");

test "the text is the one that another implementation of RFC 5802 makes" {
    // Python's hashlib and hmac made it from the password `pencil` and the salt 00 to 0f.
    const expected = "SCRAM-SHA-256$4096:AAECAwQFBgcICQoLDA0ODw==" ++
        "$zHCdol2044/ZyWzPLi7oxApCkamKw9Z+E4U/QApd/5Y=:dd5peBOitVnLNFu7VmwP+HiDaaw4OUCv396eVCWhYiE=";
    var salt: Salt = undefined;
    for (&salt, 0..) |*byte, index| byte.* = @intCast(index);
    var buffer: [text_bytes_max]u8 = undefined;
    try testing.expectEqualStrings(expected, try write(test_support.context(), &buffer, "pencil", .{ .salt = &salt }));
}

test "the longest text fills its buffer, and has its own count" {
    var buffer: [text_bytes_max]u8 = undefined;
    const text = try write(test_support.context(), &buffer, "pencil", .{ .salt = &@splat(255), .iterations = constants.iterations_max_default });
    try testing.expectEqual(text_bytes_max, text.len);
    try testing.expectStringStartsWith(text, "SCRAM-SHA-256$100000://///////////////////w==$");
}

test "a password or a count that no login can use is refused" {
    const Case = struct { password: []const u8 = "pencil", iterations: u32 = constants.iterations_min_default, expected: Error };
    const cases = [_]Case{
        .{ .password = "", .expected = error.PasswordEmpty },
        .{ .password = "l\xc3\xa1piz", .expected = error.PasswordNotAscii },
        .{ .password = &@as([limits.password_bytes_max + 1]u8, @splat('p')), .expected = error.PasswordTooLong },
        .{ .iterations = constants.iterations_min_default - 1, .expected = error.IterationsOutOfRange },
        .{ .iterations = constants.iterations_max_default + 1, .expected = error.IterationsOutOfRange },
    };
    var buffer: [text_bytes_max]u8 = undefined;
    for (cases) |case| {
        try testing.expectError(case.expected, write(test_support.context(), &buffer, case.password, .{ .salt = &@splat(1), .iterations = case.iterations }));
    }
}
