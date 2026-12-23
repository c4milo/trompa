//! What a connection costs a program, from the making of its pool of one to its first idle moment.
const std = @import("std");
const pool = @import("pool");
const sim = @import("sim");
const tls = @import("tls");
const constants = @import("constants.zig");
const Case = @import("case.zig").Case;
const Program = @import("program.zig").Program;

const Link = @import("recorded_link.zig").RecordedLink(.{ .connections = 1 });
const password = "pencil";

pub const all = [_]Case{
    .{ .name = "connect", .iterations = 1000, .setup = setup_cleartext, .run = connect_cleartext },
    .{ .name = "connect-tls-scram", .iterations = 2, .setup = setup_secure, .run = connect_secure },
};

/// A server with a certificate and a password, and a client that trusts it.
pub const Connects = struct {
    link: Link,
    entropy: sim.random.Counter,
    identity: sim.certificates.Identity,
    anchors: [1]tls.Anchor,
    anchor_memory: [sim.limits.certificate_bytes_max]u8,
};

const address: @FieldType(pool.Endpoint, "host") = .{ .address = .{ .family = .ipv4, .bytes = @splat(0) } };
const endpoints = [_]pool.Endpoint{.{ .host = address, .server_name = sim.certificates.host }};
const cleartext: pool.Config = .{ .endpoints = &endpoints, .user = "app", .auth = .trust, .tls = .cleartext };

fn setup_cleartext(program: *Program) void {
    const link = &program.connects.link;
    link.init(&cleartext);
    link.servers.start(&.{}, .{}, null);
    record(link);
}

fn connect_cleartext(program: *Program) void {
    program.connects.link.init(&cleartext);
    program.connects.link.connect();
}

fn secure(connects: *const Connects) pool.Config {
    var config = cleartext;
    config.auth = .{ .scram = .{ .password = password } };
    config.tls = .{ .verify = .{ .anchors = &connects.anchors } };
    return config;
}

fn setup_secure(program: *Program) void {
    const connects = &program.connects;
    connects.entropy = .{};
    const crypto = connects.entropy.context();
    connects.identity.load(crypto, .good) catch unreachable;
    _ = tls.read_anchors(sim.certificates.root, .web, &connects.anchor_memory, &connects.anchors) catch unreachable;
    connects.link.init(&secure(connects));
    connects.link.servers.start(&.{}, .{ .login = .{ .password = password, .iterations = constants.password_iterations } }, &.{ .crypto = crypto, .options = .{ .identity = &connects.identity } });
    record(&connects.link);
}

fn connect_secure(program: *Program) void {
    program.connects.link.init(&secure(&program.connects));
    program.connects.link.connect();
}

/// The first connection is the recorded one.
fn record(link: *Link) void {
    link.servers.record();
    link.connect();
    link.servers.replay();
}
