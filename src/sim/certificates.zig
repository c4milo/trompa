//! The certificates of the simulated server, which `tools/make_certificates.py` makes. Their names say what is
//! wrong with them.
const limits = @import("limits.zig");
const stdx = @import("stdx");
const tls = stdx.crypto.tls;

/// The root that signed them, but for `impostor` and `self_signed`.
pub const root = @embedFile("certificates/root.pem");

/// The key of `for_a_client` in its older form, a block `EC PRIVATE KEY`.
pub const sec1_key = @embedFile("certificates/for_a_client.sec1.key.pem");

/// The key of `client_rsa` in its older form, a block `RSA PRIVATE KEY`.
pub const pkcs1_key = @embedFile("certificates/client_rsa.pkcs1.key.pem");

/// The name of the server that they are for.
pub const host: []const u8 = "db.test";

/// The SHA-256 of the public key of `good`, in hexadecimal.
pub const good_pin = @embedFile("certificates/good.pin");

/// A time when all but `expired` are valid: 2026-12-22.
pub const valid_at: u64 = 1_797_897_600;
/// The first and the last second when `good` is valid.
pub const valid_from: u64 = 1_767_225_600;
pub const valid_until: u64 = 4_922_899_200;

pub const Name = enum {
    good,
    good_rsa,
    good_wildcard,
    good_intermediate,
    no_intermediate,
    private,
    expired,
    other_name,
    address,
    impostor,
    self_signed,
    signed_by_server,
    for_a_client,
    client_rsa,
    client_long,
    client_expired,
    client_impostor,

    pub fn chain(self: Name) []const u8 {
        return switch (self) {
            inline else => |name| @embedFile("certificates/" ++ @tagName(name) ++ ".pem"),
        };
    }

    pub fn key(self: Name) []const u8 {
        return switch (self) {
            inline else => |name| @embedFile("certificates/" ++ @tagName(name) ++ ".key.pem"),
        };
    }
};

/// What a server proves itself with. It does not move after `load`.
pub const Identity = struct {
    der: [limits.certificate_bytes_max]u8 = undefined,
    slices: [limits.certificates_max][]const u8 = undefined,
    chain: tls.Chain = .{},
    p256: tls.EcdsaP256Key = .{},
    rsa: tls.RsaKey = .{},
    is_rsa: bool = false,

    pub fn load(self: *Identity, crypto: stdx.crypto.Context, name: Name) !void {
        self.* = .{ .is_rsa = name == .good_rsa };
        self.chain = try tls.Chain.from_pem(name.chain(), &self.der, &self.slices);
        const leaf = self.chain.leaf();
        if (self.is_rsa) return tls.init_from_pem(crypto, &self.rsa, name.key(), leaf);
        try tls.init_from_pem(crypto, &self.p256, name.key(), leaf);
    }
};
