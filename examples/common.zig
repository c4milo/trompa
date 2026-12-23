//! What each example makes before its first query: the loop, and the configuration of the client. The configuration
//! comes from `DATABASE_URL`, such as `postgres://app:secret@db.example.com/shop?sslrootcert=ca.pem`. Without it, it
//! comes from the variables that PostgreSQL's own programs read:
//!
//! - `PGHOST` is the name of the server, and its certificate must carry it. `PGHOSTADDR` is its address, for a server
//!   that no name server knows.
//!   Each of them can be a list with commas, for a primary and its replicas. `PGPORT` is then one port, or a list too.
//! - `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD` are what they say.
//! - `PGSSLROOTCERT` is a file with the certificate of the authority that signed the server's.
//! - `PGSSLMODE` is `verify-full`, which is the default here, or `disable`. Use `disable` for a server on your own
//!   machine alone: everyone on the way can then read and change all.
//!
//! `ROTOR_BACKEND` is `io_uring`, `epoll` or `kqueue`, for a test. Without it, rotor chooses.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");

/// Room for the operations of the largest client of the examples.
const loop_options: rotor.Loop.Options = .{ .operations = 256 };
/// The longest file of certificates, and the most certificates in it.
const certificate_bytes_max = 65_536;
const certificates_max = 16;
/// The most servers in `PGHOST`.
const endpoints_max = 4;
const port_default = 5432;
/// The longest texts of a `DATABASE_URL`.
const url_bytes_max = 4096;

/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;

/// Starts the loop where it lies. It does not move after this.
pub fn start_loop(loop: *rotor.Loop, init: std.process.Init) !void {
    if (init.environ_map.get("ROTOR_BACKEND")) |name| {
        try rotor.require_backend(std.meta.stringToEnum(rotor.Backend, name) orelse return error.UnknownBackend);
    }
    try loop.init(&loop_memory, &loop_options);
}

/// The configuration of a client, and the memory that it points to.
pub const Settings = struct {
    url: trompa.ConnectionUrl,
    url_texts: [url_bytes_max]u8,
    endpoints: [endpoints_max]trompa.Endpoint,
    file: [certificate_bytes_max]u8,
    certificates: [certificate_bytes_max]u8,
    anchors: [certificates_max]trompa.tls.Anchor,
    config: trompa.Config,

    /// Reads the environment and the file.
    pub fn read(settings: *Settings, init: std.process.Init) !void {
        const environment = init.environ_map;
        if (environment.get("DATABASE_URL")) |text| return settings.read_url(init, text);
        settings.config = .{
            .endpoints = try settings.read_endpoints(environment),
            .user = environment.get("PGUSER") orelse return error.NoUser,
            .database = environment.get("PGDATABASE"),
            .auth = .{ .scram = .{ .password = environment.get("PGPASSWORD") orelse return error.NoPassword } },
            .tls = try settings.read_tls(init),
        };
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
            // An address is no name, so the certificate must carry the name.
            endpoint.* = .{ .host = .{ .name = addresses.next() orelse return error.NoAddress }, .port = port, .server_name = name };
        }
        return if (names.next() == null) &settings.endpoints else error.TooManyHosts;
    }

    fn read_url(settings: *Settings, init: std.process.Init, text: []const u8) !void {
        settings.url = try trompa.ConnectionUrl.parse(text, &settings.url_texts);
        const anchors = if (settings.url.is_cleartext) &.{} else try settings.read_anchors(init, settings.url.root_certificates);
        settings.config = settings.url.config(anchors);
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
