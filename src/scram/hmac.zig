//! HMAC-SHA-256 (RFC 2104) with a key that signs many messages. The hash of the key's two blocks is kept,
//! so each signature of a short message costs two blocks and not four (RFC 2104 §4).
const std = @import("std");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const Context = stdx.crypto.Context;
const Sha256 = stdx.crypto.hash.Sha256;

pub const Digest = [constants.digest_bytes]u8;

pub fn sha256(crypto: Context, digest: *Digest, bytes: []const u8) void {
    // The one failure is a description of another CPU, and `Context` holds that of this one.
    crypto.hash.sha256(digest, bytes) catch unreachable;
}

pub const HmacKey = struct {
    /// SHA-256 after the key's block with `inner_pad`, and with `outer_pad`.
    inner: Sha256,
    outer: Sha256,

    pub fn init(crypto: Context, key: []const u8) HmacKey {
        var block: [constants.block_bytes]u8 = @splat(0);
        defer wipe(&block);
        if (key.len > block.len) {
            sha256(crypto, block[0..constants.digest_bytes], key);
        } else {
            @memcpy(block[0..key.len], key);
        }
        return .{ .inner = start(crypto, &block, constants.inner_pad), .outer = start(crypto, &block, constants.outer_pad) };
    }

    fn start(crypto: Context, block: *const [constants.block_bytes]u8, pad: u8) Sha256 {
        var padded: [constants.block_bytes]u8 = undefined;
        defer wipe(&padded);
        for (&padded, block) |*to, from| to.* = from ^ pad;
        // As in `sha256`.
        var hash = Sha256.init(crypto) catch unreachable;
        hash.update(&padded);
        return hash;
    }

    /// The signature of the parts, one after the other.
    pub fn sign(self: *const HmacKey, parts: []const []const u8) Digest {
        var digest: Digest = undefined;
        var inner = self.inner;
        for (parts) |part| inner.update(part);
        inner.final(&digest);
        var outer = self.outer;
        outer.update(&digest);
        outer.final(&digest);
        return digest;
    }
};

/// Overwrites a secret. The compiler keeps the write, although nothing reads the memory after it.
pub fn wipe(secret: anytype) void {
    std.crypto.secureZero(u8, std.mem.asBytes(secret));
}

// Tests.

const testing = std.testing;
const test_support = @import("test_support.zig");

test "a signature is that of stdx, for a key of any length and a message in any parts" {
    const crypto = test_support.context();
    const text = "a message of several parts";
    const key_bytes = [_]u8{'k'} ** 200;
    for (0..key_bytes.len) |length| {
        const key = key_bytes[0..length];
        var expected: Digest = undefined;
        try crypto.hash.hmac(&expected, &.{ .algorithm = .sha256, .key = key, .message = text });
        const at = length % text.len;
        const signed = HmacKey.init(crypto, key).sign(&.{ text[0..at], "", text[at..] });
        try testing.expectEqualSlices(u8, &expected, &signed);
    }
}
