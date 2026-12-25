//! A server with a certificate, and a client that knows its root.
const std = @import("std");
const certificate_fixtures = @import("certificate_fixtures.zig");
const connection_link = @import("connection_link.zig");
const limits = @import("limits.zig");
const sim = @import("sim");
const tls = @import("tls");
const certificates = sim.certificates;
const Options = connection_link.Options;

pub const Fixture = struct {
    random: sim.random.Counter = .{},
    identity: certificates.Identity = .{},
    root: [limits.root_bytes_max]u8 = undefined,
    anchors: [1]tls.Anchor = undefined,
    pins: [1]tls.Pin = undefined,
    /// What a client shows, after `options_with_certificate`.
    client: tls.Identity = .{},

    /// Loads where it lies, and does not move after this.
    pub fn load(self: *Fixture, name: certificates.Name, profile: tls.Profile) !void {
        self.* = .{};
        try self.identity.load(self.random.context(), name);
        _ = try tls.read_anchors(certificates.root, profile, &self.root, &self.anchors);
        _ = try std.fmt.hexToBytes(&self.pins[0], certificates.good_pin);
    }

    /// A client that checks everything, and a server that does nothing wrong but for its certificate.
    pub fn options(self: *const Fixture) Options.Tls {
        return .{
            .server = .{ .identity = &self.identity },
            .trust = .{ .verify = .{ .anchors = &self.anchors, .server_name = certificates.host } },
        };
    }

    /// The same with a client that shows `name`, and a server that takes no client without a certificate.
    pub fn options_with_certificate(self: *Fixture, name: certificates.Name) !Options.Tls {
        try self.client.read(self.random.context(), &certificate_fixtures.shown(name));
        var found = self.options();
        found.identity = &self.client;
        found.server.clients = .{ .anchors = &self.anchors, .is_required = true };
        return found;
    }

    /// The hash of the certificate that a login is bound to. The certificates are signed with SHA-256.
    pub fn end_point(self: *const Fixture) [std.crypto.hash.sha2.Sha256.digest_length]u8 {
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(self.identity.chain.leaf(), &digest, .{});
        return digest;
    }
};
