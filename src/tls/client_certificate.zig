//! What a client shows to a server that asks for a certificate (docs/design.md §10, "A certificate of the client").
//! trompa reads no file.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");
const stdx = @import("stdx");
const tls = stdx.crypto.tls;

/// The certificate of a program and its key, each as the text of a PEM file.
pub const ClientCertificate = struct {
    /// The certificate of the program, and behind it each one between that and an authority that the server knows.
    certificates: []const u8,
    /// The key of the first certificate, in a block `PRIVATE KEY` or `EC PRIVATE KEY`. It is of P-256, or of RSA with
    /// 2,048 to 4,096 bits, and it has no passphrase. A block `RSA PRIVATE KEY` is refused.
    key: []const u8,
};

/// The same, as a session reads it. It does not move after `read`, and it stays until the last handshake with it is over.
pub const Identity = struct {
    der: [limits.client_certificates_bytes_max]u8 = undefined,
    slices: [limits.client_certificates_max][]const u8 = undefined,
    chain: tls.Chain = .{},
    kind: enum { none, ecdsa_p256, rsa } = .none,
    ecdsa_p256: tls.EcdsaP256Key = .{},
    rsa: tls.RsaKey = .{},

    /// Copies what it needs of both texts. An error says that a text is not what `ClientCertificate` asks for, that the
    /// key is of another certificate, or that the certificates are too many or too long.
    pub fn read(self: *Identity, crypto: stdx.crypto.Context, certificate: *const ClientCertificate) error{Invalid}!void {
        self.wipe();
        self.chain = try tls.Chain.from_pem(certificate.certificates, &self.der, &self.slices);
        assert(self.chain.certs.len > 0 and self.chain.certs.len <= self.slices.len);
        if (tls.init_from_pem(crypto, &self.ecdsa_p256, certificate.key, self.chain.leaf())) {
            self.kind = .ecdsa_p256;
        } else |_| {
            try tls.init_from_pem(crypto, &self.rsa, certificate.key, self.chain.leaf());
            self.kind = .rsa;
        }
    }

    /// Makes a client with these options show the certificate.
    pub fn add_to(self: *const Identity, options: *tls.ClientOptions) void {
        const chain = self.chain.certs;
        switch (self.kind) {
            .none => unreachable,
            .ecdsa_p256 => options.ecdsa_p256 = .{ .chain = chain, .public_key = &self.ecdsa_p256.public_key, .private_key = &self.ecdsa_p256.private_key },
            .rsa => options.rsa_pss = .{ .chain = chain, .public_key = self.rsa.public_key(), .private_key = &self.rsa },
        }
    }

    pub fn wipe(self: *Identity) void {
        self.ecdsa_p256.wipe();
        self.rsa.wipe();
        self.kind = .none;
    }
};
