//! The certificates that a program trusts, from the text of a PEM file. trompa reads no file.
const std = @import("std");
const limits = @import("limits.zig");
const stdx = @import("stdx");
const tls = stdx.crypto.tls;

/// A root certificate, as `read_anchors` writes it. A program gives the memory and reads no field. Its bytes lie in the
/// caller's memory, and stay there while a session uses them.
pub const Anchor = tls.Anchors.Entry;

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
    const read = try tls.Anchors.from_pem(pem, der, memory[0..@min(memory.len, limits.anchors_max)]);
    std.debug.assert(read.entries.len <= memory.len);
    if (profile == .private) for (0..read.entries.len) |index| {
        var anchor = read.get(index);
        anchor.rfc5280 = true;
        _ = try tls.Anchors.init(&.{anchor}, memory[index..][0..1]);
    };
    return read.entries;
}

const testing = std.testing;

test "a text with no certificate, or with more than the memory, is refused" {
    var der: [8]u8 = undefined;
    var memory: [1]Anchor = undefined;
    for ([_][]const u8{ "", "no certificate", "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n" }) |pem| {
        try testing.expectError(error.Invalid, read_anchors(pem, .web, &der, &memory));
    }
}
