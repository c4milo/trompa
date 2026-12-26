//! The keys of a login (RFC 5802 §3). The password becomes a key through many iterations, which take
//! milliseconds. So `Derivation` runs them in steps, and the program does other work between two steps.
const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const constants = @import("constants.zig");
const hmac = @import("hmac.zig");
const limits = @import("limits.zig");
const Context = stdx.crypto.Context;
const Digest = hmac.Digest;
const HmacKey = hmac.HmacKey;

/// What a login needs of the password. The password itself cannot be read from them.
pub const Keys = struct {
    client: Digest,
    server: Digest,

    /// The keys of a password that went through its iterations (RFC 5802 §3, SaltedPassword).
    pub fn from_salted(crypto: Context, salted: *const Digest) Keys {
        var key = HmacKey.init(crypto, salted);
        defer hmac.wipe(&key);
        return .{ .client = key.sign(&.{constants.client_key_text}), .server = key.sign(&.{constants.server_key_text}) };
    }

    /// The client's proof: its key, hidden by a signature that the server can make too.
    pub fn proof(self: *const Keys, crypto: Context, signed: []const []const u8) Digest {
        var stored: Digest = undefined;
        defer hmac.wipe(&stored);
        hmac.sha256(crypto, &stored, &self.client);
        const key = HmacKey.init(crypto, &stored);
        var proof_of_client = key.sign(signed);
        for (&proof_of_client, self.client) |*byte, secret| byte.* ^= secret;
        return proof_of_client;
    }

    /// What the server must send. Only a server that has the keys of this password can make it.
    pub fn server_signature(self: *const Keys, crypto: Context, signed: []const []const u8) Digest {
        return HmacKey.init(crypto, &self.server).sign(signed);
    }
};

/// RFC 5802 §2.2, "Hi": the XOR of a chain of signatures, each of the one before it.
pub const Derivation = struct {
    crypto: Context,
    key: HmacKey,
    last: Digest,
    sum: @Vector(constants.digest_bytes, u8),
    iterations_left: u32,

    pub fn init(crypto: Context, password: []const u8, salt: []const u8, iterations: u32) Derivation {
        assert(iterations > 0);
        const key = HmacKey.init(crypto, password);
        const first = key.sign(&.{ salt, constants.first_block });
        return .{ .crypto = crypto, .key = key, .last = first, .sum = first, .iterations_left = iterations - 1 };
    }

    /// Runs one step. True says that the keys are ready.
    pub fn advance(self: *Derivation) bool {
        const count = @min(self.iterations_left, limits.step_iterations_max);
        for (0..count) |_| {
            self.last = self.key.sign(&.{&self.last});
            self.sum ^= self.last;
        }
        self.iterations_left -= count;
        return self.iterations_left == 0;
    }

    pub fn finish(self: *Derivation) Keys {
        assert(self.iterations_left == 0);
        defer hmac.wipe(self);
        var salted: Digest = self.sum;
        defer hmac.wipe(&salted);
        return .from_salted(self.crypto, &salted);
    }
};

/// The keys of the last login that worked. A server gives each user the same salt until the password
/// changes, so the next login needs no derivation (RFC 5802 §5.1, attribute "i").
pub const KeyCache = struct {
    salt: [limits.salt_bytes_max]u8 = undefined,
    salt_bytes: usize = 0,
    /// Zero when the cache is empty.
    iterations: u32 = 0,
    keys: Keys = undefined,

    pub fn find(self: *const KeyCache, salt: []const u8, iterations: u32) ?Keys {
        if (self.iterations != iterations) return null;
        return if (std.mem.eql(u8, self.salt[0..self.salt_bytes], salt)) self.keys else null;
    }

    pub fn store(self: *KeyCache, salt: []const u8, iterations: u32, keys: *const Keys) void {
        assert(salt.len <= self.salt.len);
        assert(iterations > 0);
        @memcpy(self.salt[0..salt.len], salt);
        self.salt_bytes = salt.len;
        self.iterations = iterations;
        self.keys = keys.*;
    }

    pub fn wipe(self: *KeyCache) void {
        hmac.wipe(&self.keys);
        self.iterations = 0;
    }
};

// Tests.

const testing = std.testing;
const test_support = @import("test_support.zig");

/// Derives the keys and counts the steps.
fn derive(password: []const u8, salt: []const u8, iterations: u32, steps: *usize) Digest {
    var derivation: Derivation = .init(test_support.context(), password, salt, iterations);
    steps.* = 1;
    while (!derivation.advance()) steps.* += 1;
    return derivation.sum;
}

test "the steps give the key that stdx gives in one call" {
    const step = limits.step_iterations_max;
    const password = [_]u8{'p'} ** limits.password_bytes_max;
    const cases = [_]struct { password_bytes: usize, salt: []const u8, iterations: u32, steps: usize }{
        .{ .password_bytes = 0, .salt = "salt", .iterations = 1, .steps = 1 },
        .{ .password_bytes = 6, .salt = "", .iterations = 2, .steps = 1 },
        .{ .password_bytes = 63, .salt = "salt", .iterations = step, .steps = 1 },
        .{ .password_bytes = 64, .salt = "salt" ** 32, .iterations = step + 1, .steps = 1 },
        .{ .password_bytes = 65, .salt = "salt", .iterations = step + 2, .steps = 2 },
        .{ .password_bytes = password.len, .salt = "salt", .iterations = 4096, .steps = 16 },
    };
    for (cases) |case| {
        var expected: Digest = undefined;
        const text = password[0..case.password_bytes];
        try test_support.context().scram.pbkdf2_hmac_sha256(&expected, &.{ .password = text, .salt = case.salt, .iteration_count = case.iterations });
        var steps: usize = undefined;
        try testing.expectEqualSlices(u8, &expected, &derive(text, case.salt, case.iterations, &steps));
        try testing.expectEqual(case.steps, steps);
    }
}

test "the keys give the proof and the signature of the example of RFC 7677" {
    const crypto = test_support.context();
    const signed = [_][]const u8{
        "n=user,r=rOprNGfwEbeRWgbNEkqO,",
        "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096,",
        "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0",
    };
    var salt_buffer: [limits.salt_bytes_max]u8 = undefined;
    const salt = try stdx.crypto.scram.base64_decode(&salt_buffer, "W22ZaJ0SNY7soEsUEjb6gQ==");
    var derivation: Derivation = .init(crypto, "pencil", salt, 4096);
    while (!derivation.advance()) {}
    const keys = derivation.finish();
    try expect_base64("dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=", &keys.proof(crypto, &signed));
    try expect_base64("6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=", &keys.server_signature(crypto, &signed));
}

fn expect_base64(expected: []const u8, digest: *const Digest) !void {
    var buffer: [stdx.crypto.scram.base64_len(constants.digest_bytes)]u8 = undefined;
    try testing.expectEqualStrings(expected, try stdx.crypto.scram.base64_encode(&buffer, digest));
}

test "the cache gives its keys for the same salt and count alone" {
    const keys: Keys = .{ .client = @splat(1), .server = @splat(2) };
    var cache: KeyCache = .{};
    try testing.expectEqual(null, cache.find("", 0 + 1));
    cache.store("salt", 4096, &keys);
    try testing.expectEqual(keys, cache.find("salt", 4096).?);
    try testing.expectEqual(null, cache.find("salt", 4097));
    try testing.expectEqual(null, cache.find("sal", 4096));
    try testing.expectEqual(null, cache.find("salz", 4096));
    cache.wipe();
    try testing.expectEqual(null, cache.find("salt", 4096));
    try testing.expectEqual(@as(Digest, @splat(0)), cache.keys.client);
}
