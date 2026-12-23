//! Servers with a certificate and a password, and what a pool needs to trust them.
const pool = @import("pool");
const sim = @import("sim");
const tls = @import("tls");
const Network = @import("network.zig").Network;

const password = "pencil";
const host = sim.certificates.host;
const endpoints = [_]pool.Endpoint{
    .{ .host = .{ .name = "db0" }, .server_name = host },
    .{ .host = .{ .name = "db1" }, .server_name = host },
    .{ .host = .{ .name = "db2" }, .server_name = host },
};

pub const Trusted = struct {
    random: sim.random.Counter,
    identity: sim.certificates.Identity,
    anchors: [1]tls.Anchor,
    memory: [sim.limits.certificate_bytes_max]u8,

    /// Loads where it lies, and does not move after this.
    pub fn load(self: *Trusted, name: sim.certificates.Name) !void {
        self.random = .{};
        try self.identity.load(self.random.context(), name);
        _ = try tls.read_anchors(sim.certificates.root, .web, &self.memory, &self.anchors);
    }

    /// Makes a pool ask for TLS and a login.
    pub fn configure(self: *const Trusted, config: *pool.Config) void {
        config.endpoints = endpoints[0..config.endpoints.len];
        config.tls = .{ .verify = .{ .anchors = &self.anchors } };
        config.auth = .{ .scram = .{ .password = password, .iterations_min = 1 } };
    }

    /// Makes each server of a network answer as `configure` asks.
    pub fn serve(self: *Trusted, network: *Network) void {
        self.random = .{};
        network.tls = .{ .crypto = self.random.context(), .options = .{ .identity = &self.identity } };
        for (&network.hosts) |*server| server.options.login = .{ .password = password };
    }
};
