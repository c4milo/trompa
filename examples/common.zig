//! What each example makes before its first query: the loop, and the configuration of the client. The configuration
//! comes from `DATABASE_URL`, such as `postgres://app:secret@db.example.com/shop?sslrootcert=ca.pem`. Without it, it
//! comes from the variables that PostgreSQL's own programs read:
//!
//! - `PGHOST` is the name of the server, and its certificate must carry it. `PGHOSTADDR` is its address, for a server
//!   that no name server knows.
//!   A `PGHOST` that starts with a slash is the directory of a Unix socket, for a server on this machine. Such a server
//!   needs no `PGSSLROOTCERT`, and no `PGPASSWORD` when it knows the user by `peer`.
//!   Each of them can be a list with commas, for a primary and its replicas. `PGPORT` is then one port, or a list too.
//! - `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD` are what they say.
//! - `PGSSLROOTCERT` is a file with the certificate of the authority that signed the server's.
//! - `PGSSLCERT` and `PGSSLKEY` are files with a certificate of the client and its key, for a server that asks for one.
//!   Such a server can need no `PGPASSWORD`.
//! - `PGSSLMODE` is `verify-full`, which is the default here, or `disable`. Use `disable` for a server on your own
//!   machine alone: everyone on the way can then read and change all.
//!
//! `ROTOR_BACKEND` is `io_uring`, `epoll` or `kqueue`, for a test. Without it, rotor chooses.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");

/// Space for the operations of the largest client of the examples.
const loop_options: rotor.Loop.Options = .{ .operations = 256 };
/// The longest file of certificates, and the most certificates in it.
const certificate_bytes_max = 65_536;
const certificates_max = 16;
/// The longest file of a private key.
const key_bytes_max = 16_384;
/// The most servers in `PGHOST`.
const endpoints_max = 4;
const port_default = 5432;
/// The longest texts of a `DATABASE_URL`.
const url_bytes_max = 4096;

/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;

/// Starts the loop where it lies. It does not move after this.
pub fn start_loop(loop: *rotor.Loop, init: std.process.Init) !void {
    try require_backend(init);
    try loop.init(&loop_memory, &loop_options);
}

/// Makes rotor run the backend that `ROTOR_BACKEND` names.
pub fn require_backend(init: std.process.Init) !void {
    const name = init.environ_map.get("ROTOR_BACKEND") orelse return;
    try rotor.require_backend(std.meta.stringToEnum(rotor.Backend, name) orelse return error.UnknownBackend);
}

/// The configuration of a client, and the memory that it points to.
pub const Settings = struct {
    url: trompa.ConnectionUrl,
    url_texts: [url_bytes_max]u8,
    endpoints: [endpoints_max]trompa.Endpoint,
    file: [certificate_bytes_max]u8,
    certificates: [certificate_bytes_max]u8,
    anchors: [certificates_max]trompa.tls.Anchor,
    client_certificates_path: ?[]const u8,
    client_certificates: [certificate_bytes_max]u8,
    client_key_path: ?[]const u8,
    client_key: [key_bytes_max]u8,
    config: trompa.Config,

    /// Reads the environment and the files.
    pub fn read(settings: *Settings, init: std.process.Init) !void {
        const environment = init.environ_map;
        if (environment.get("DATABASE_URL")) |text| return settings.read_url(init, text);
        const endpoints = try settings.read_endpoints(environment);
        const tls: trompa.Tls = if (is_local(endpoints)) .cleartext else try settings.read_tls(init);
        // Without TLS, nobody asks for a certificate.
        settings.client_certificates_path = if (tls == .cleartext) null else environment.get("PGSSLCERT");
        settings.client_key_path = environment.get("PGSSLKEY");
        const client_certificate = try settings.read_client_certificate(init);
        settings.config = .{
            .endpoints = endpoints,
            .user = environment.get("PGUSER") orelse return error.NoUser,
            .database = environment.get("PGDATABASE"),
            .auth = try read_auth(environment, endpoints, client_certificate != null),
            .tls = tls,
            .client_certificate = client_certificate,
        };
    }

    fn read_auth(environment: *const std.process.Environ.Map, endpoints: []const trompa.Endpoint, has_certificate: bool) !trompa.Auth {
        if (environment.get("PGPASSWORD")) |password| return .{ .scram = .{ .password = password } };
        if (is_local(endpoints)) return .trust;
        return if (has_certificate) .certificate else error.NoPassword;
    }

    /// Whether each server is on this machine, behind a Unix socket. PostgreSQL has no TLS there.
    fn is_local(endpoints: []const trompa.Endpoint) bool {
        for (endpoints) |*endpoint| if (endpoint.host != .socket_directory) return false;
        return true;
    }

    fn read_endpoints(settings: *Settings, environment: *const std.process.Environ.Map) ![]const trompa.Endpoint {
        const text = environment.get("PGHOST") orelse return error.NoHost;
        var names = std.mem.splitScalar(u8, text, ',');
        var addresses = std.mem.splitScalar(u8, environment.get("PGHOSTADDR") orelse text, ',');
        var ports = std.mem.splitScalar(u8, environment.get("PGPORT") orelse "", ',');
        var port: u16 = port_default;
        for (&settings.endpoints, 0..) |*endpoint, count| {
            const name = names.next() orelse return settings.endpoints[0..count];
            if (ports.next()) |digits| port = if (digits.len == 0) port_default else try std.fmt.parseInt(u16, digits, 10);
            endpoint.* = endpoint_of(name, addresses.next() orelse return error.NoAddress, port);
        }
        return if (names.next() == null) &settings.endpoints else error.TooManyHosts;
    }

    fn endpoint_of(name: []const u8, address: []const u8, port: u16) trompa.Endpoint {
        if (std.mem.startsWith(u8, name, "/")) return .{ .host = .{ .socket_directory = name }, .port = port };
        // An address is no name, so the certificate must carry the name.
        return .{ .host = .{ .name = address }, .port = port, .server_name = name };
    }

    fn read_url(settings: *Settings, init: std.process.Init, text: []const u8) !void {
        settings.url = try trompa.ConnectionUrl.parse(text, &settings.url_texts);
        const anchors = if (settings.url.needs_anchors()) try settings.read_anchors(init, settings.url.root_certificates) else &.{};
        settings.config = settings.url.config(anchors);
        settings.client_certificates_path = settings.url.client_certificates;
        settings.client_key_path = settings.url.client_key;
        settings.config.client_certificate = try settings.read_client_certificate(init);
    }

    /// The certificate that the client shows, and its key, as their files are now. Null when the settings name none. The
    /// client copies both texts, so the next call can use the same memory.
    pub fn read_client_certificate(settings: *Settings, init: std.process.Init) !?trompa.ClientCertificate {
        const certificates_path = settings.client_certificates_path orelse return null;
        const key_path = settings.client_key_path orelse return error.NoClientKey;
        const directory = std.Io.Dir.cwd();
        return .{
            .certificates = try directory.readFile(init.io, certificates_path, &settings.client_certificates),
            .key = try directory.readFile(init.io, key_path, &settings.client_key),
        };
    }

    /// TLS and the check of the certificate are the default, and trompa never turns to cleartext when TLS fails.
    fn read_tls(settings: *Settings, init: std.process.Init) !trompa.Tls {
        const mode = init.environ_map.get("PGSSLMODE") orelse "verify-full";
        if (std.mem.eql(u8, mode, "disable")) return .cleartext;
        if (!std.mem.eql(u8, mode, "verify-full")) return error.UnknownSslMode;
        return .{ .verify = .{ .anchors = try settings.read_anchors(init, null) } };
    }

    /// The authorities that the program trusts, from the file at `path` or at `PGSSLROOTCERT`.
    fn read_anchors(settings: *Settings, init: std.process.Init, path: ?[]const u8) ![]const trompa.tls.Anchor {
        const chosen = path orelse init.environ_map.get("PGSSLROOTCERT") orelse return error.NoRootCertificate;
        const pem = try std.Io.Dir.cwd().readFile(init.io, chosen, &settings.file);
        return trompa.tls.read_anchors(pem, .private, &settings.certificates, &settings.anchors);
    }
};
