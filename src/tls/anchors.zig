//! The certificates that a program trusts, from the text of a PEM file. trompa reads no file.
const std = @import("std");
const limits = @import("limits.zig");
const stdx = @import("stdx");
const tls = stdx.crypto.tls;

/// A root certificate. Its slices lie in the caller's memory, and stay there while a session uses them.
pub const Anchor = tls.TrustAnchor;

/// What a chain must hold beside its signatures, its dates and its name.
pub const Profile = enum {
    /// The rules for public certificates: the server's certificate states its names and that it is for a
    /// server.
    web,
    /// The rules of RFC 5280 alone. A company's own CA often leaves out what the other profile asks for. A
    /// certificate with no list of names matches by its common name, as PostgreSQL's documentation makes it.
    private,
};

/// Reads each CERTIFICATE block of `pem`. The decoded bytes go to `der`, for which three quarters of the
/// length of `pem` is enough. The text between the blocks is skipped.
pub fn read_anchors(pem: []const u8, profile: Profile, der: []u8, memory: []Anchor) error{Invalid}![]const Anchor {
    const read = try tls.Anchors.from_pem(.{ .anchors_max = limits.anchors_max }, pem, der, memory[0..@min(memory.len, limits.anchors_max)]);
    std.debug.assert(read.anchors.len <= memory.len);
    const anchors = memory[0..read.anchors.len];
    for (anchors) |*anchor| anchor.rfc5280 = profile == .private;
    return anchors;
}

const testing = std.testing;

test "a text with no certificate, or with more than the memory, is refused" {
    var der: [8]u8 = undefined;
    var memory: [1]Anchor = undefined;
    for ([_][]const u8{ "", "no certificate", "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n" }) |pem| {
        try testing.expectError(error.Invalid, read_anchors(pem, .web, &der, &memory));
    }
}
