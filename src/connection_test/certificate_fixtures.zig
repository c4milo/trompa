//! What a client shows to a server, for the tests of a connection and of a pool.
const std = @import("std");
const testing = std.testing;
const certificates = @import("sim").certificates;
const tls = @import("tls");

pub fn shown(name: certificates.Name) tls.ClientCertificate {
    return .{ .certificates = name.chain(), .key = name.key() };
}

pub fn expect_wiped(identity: *const tls.Identity) !void {
    try testing.expect(identity.kind == .none);
    try testing.expect(std.mem.allEqual(u8, &identity.ecdsa_p256.private_key, 0) and std.mem.allEqual(u8, &identity.rsa.bytes, 0));
}
