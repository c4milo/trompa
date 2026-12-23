//! What each example makes before its first query: the loop, the clocks, the random source, and the configuration
//! of the pool. The configuration comes from the variables that PostgreSQL's own programs read:
//!
//! - `PGHOST` is the name of the server, and its certificate must carry it. `PGHOSTADDR` is its address.
//! - `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD` are what they say.
//! - `PGSSLROOTCERT` is a file with the certificate of the authority that signed the server's.
//! - `PGSSLMODE` is `verify-full`, which is the default here, or `disable`. Use `disable` for a server on your own
//!   machine alone: everyone on the way can then read and change all.
//!
//! `ROTOR_BACKEND` is `io_uring`, `epoll` or `kqueue`, for a test. Without it, rotor chooses.
const std = @import("std");
const cocuyo = @import("cocuyo");
const rotor = @import("rotor");
const stdx = @import("stdx");
const trompa = @import("trompa");

/// Room for the operations of the largest example, which has a resolver on the loop too.
const loop_options: rotor.Loop.Options = .{ .operations = 1024 };
const events_per_tick = 64;
/// The longest file of certificates, and the most certificates in it.
const certificate_bytes_max = 65_536;
const certificates_max = 16;

/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;

pub const Host = struct {
    io: std.Io,
    crypto: stdx.crypto.Context,
    loop: rotor.Loop,
    events: [events_per_tick]rotor.Event,

    /// Starts the host where it lies. A loop does not move after its `init`.
    pub fn init(host: *Host, process: std.process.Init) !void {
        if (process.environ_map.get("ROTOR_BACKEND")) |name| {
            try rotor.require_backend(std.meta.stringToEnum(rotor.Backend, name) orelse return error.UnknownBackend);
        }
        host.io = process.io;
        const features = stdx.platform.CpuFeatures.detect();
        host.crypto = stdx.crypto.init(features, .{ .ptr = host, .fillFn = fill });
        try host.loop.init(&loop_memory, &loop_options);
    }

    /// The operating system's entropy. A draw that fails ends the program.
    fn fill(pointer: *anyopaque, bytes: []u8) void {
        const host: *Host = @ptrCast(@alignCast(pointer));
        host.io.randomSecure(bytes) catch |err| std.debug.panic("no entropy: {t}", .{err});
    }

    pub fn now(host: *Host) trompa.Now {
        return .{
            .monotonic_ns = @intCast(std.Io.Clock.awake.now(host.io).nanoseconds),
            .unix_seconds = @intCast(std.Io.Clock.real.now(host.io).toSeconds()),
        };
    }

    /// One tick: waits for an event or for the driver's next deadline, then gives each event to
    /// the driver. `apply` returns false for an event of another part of the program.
    pub fn tick(host: *Host, driver: anytype) !void {
        driver.drive(host.now());
        host.loop.wait_until(driver.limit());
        const count = try host.loop.tick(&host.events, rotor.constants.wait_ns_max);
        const now_after = host.now();
        for (host.events[0..count]) |event| {
            if (!driver.apply(event, now_after)) return error.UnexpectedEvent;
        }
        driver.drive(now_after);
    }
};

/// The configuration of a pool, and the memory that it points to.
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
            .host = if (environment.get("PGHOSTADDR")) |text| .{ .address = try parse_address(text) } else .{ .name = name },
            .port = if (environment.get("PGPORT")) |text| try std.fmt.parseInt(u16, text, 10) else 5432,
            // An address has no name to check, so an endpoint that is an address also states the name.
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

/// cocuyo reads the text of an address. A program with addresses of its own needs no cocuyo.
fn parse_address(text: []const u8) !trompa.Address {
    const address = cocuyo.Address.parse(text) orelse return error.BadAddress;
    return .{ .family = if (address.family == .ipv4) .ipv4 else .ipv6, .bytes = address.octets };
}
