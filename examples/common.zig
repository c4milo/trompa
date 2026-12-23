//! What each example makes before its first query: the loop, and the configuration of the client. The configuration
//! comes from the variables that PostgreSQL's own programs read:
//!
//! - `PGHOST` is the name of the server, and its certificate must carry it. `PGHOSTADDR` is its address, for a server
//!   that no name server knows.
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
    endpoints: [1]trompa.Endpoint,
    file: [certificate_bytes_max]u8,
    certificates: [certificate_bytes_max]u8,
    anchors: [certificates_max]trompa.tls.Anchor,
    config: trompa.Config,

    /// Reads the environment and the file.
    pub fn read(settings: *Settings, init: std.process.Init) !void {
        const environment = init.environ_map;
        const name = environment.get("PGHOST") orelse return error.NoHost;
        settings.endpoints = .{.{
            .host = .{ .name = environment.get("PGHOSTADDR") orelse name },
            .port = if (environment.get("PGPORT")) |text| try std.fmt.parseInt(u16, text, 10) else 5432,
            // An address is no name, so the certificate must carry this one.
            .server_name = name,
        }};
        settings.config = .{
            .endpoints = &settings.endpoints,
            .user = environment.get("PGUSER") orelse return error.NoUser,
            .database = environment.get("PGDATABASE"),
            .auth = .{ .scram = .{ .password = environment.get("PGPASSWORD") orelse return error.NoPassword } },
            .tls = try settings.read_tls(init),
        };
    }

    /// TLS and the check of the certificate are the default, and trompa never turns to cleartext when TLS fails.
    fn read_tls(settings: *Settings, init: std.process.Init) !trompa.Tls {
        const mode = init.environ_map.get("PGSSLMODE") orelse "verify-full";
        if (std.mem.eql(u8, mode, "disable")) return .cleartext;
        if (!std.mem.eql(u8, mode, "verify-full")) return error.UnknownSslMode;
        const path = init.environ_map.get("PGSSLROOTCERT") orelse return error.NoRootCertificate;
        const pem = try std.Io.Dir.cwd().readFile(init.io, path, &settings.file);
        const anchors = try trompa.tls.read_anchors(pem, .private, &settings.certificates, &settings.anchors);
        return .{ .verify = .{ .anchors = anchors } };
    }
};
