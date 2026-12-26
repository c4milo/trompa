//! The resolver of a client: the name servers that it asks, its start on the client's loop, and its end.
const std = @import("std");
const cocuyo = @import("cocuyo");
const cocuyo_rotor = @import("cocuyo_rotor");
const rotor = @import("rotor");
const constants = @import("constants.zig");
const known_names = @import("known_names.zig");
const limits = @import("limits.zig");

pub const StartError = known_names.ReadError || cocuyo_rotor.InitError;

/// Starts the resolver on the loop of the client. `seed` is a draw from the random bytes of the system.
pub fn start(self: anytype, name_servers: anytype, seed: u64, now_ns: u64) StartError!void {
    var config = if (name_servers.len > 0) keep_name_servers(self, name_servers) else try read_name_servers(self);
    config.servers = try keep_reachable(self.name_servers.servers[0..config.servers.len], has_family(.ipv4), has_family(.ipv6));
    // The next connection asks again, so a server that moved is found. Thus the resolver has no cache.
    const loop = if (@TypeOf(self.*).kind == .hosted) self.loop else resolver_options(self);
    self.resolver.init(loop, &config, null, seed, now_ns) catch |err| {
        // On a reactor, the resolver takes its events itself. Without an end, it would receive again after each one.
        if (@TypeOf(self.*).kind == .attached and err != error.UdpPayloadTooLarge) self.resolver.deinit();
        return err;
    };
    self.resolver_phase = .running;
}

/// The resolver makes the client's own task run when it has an address.
fn resolver_options(self: anytype) cocuyo_rotor.AttachedOptions {
    return .{ .loop = self.attached.loop, .group = self.attached.group, .results = &self.task };
}

fn keep_name_servers(self: anytype, name_servers: anytype) cocuyo.Config {
    for (name_servers, self.name_servers.servers[0..name_servers.len]) |*from, *server| {
        server.* = .{ .endpoint = .{ .address = .{ .family = if (from.address.family == .ipv4) .ipv4 else .ipv6, .octets = from.address.bytes }, .port = from.port } };
    }
    return .{ .servers = self.name_servers.servers[0..name_servers.len], .search = &.{} };
}

/// A machine without the file has a name server of its own, by resolv.conf(5).
fn read_name_servers(self: anytype) known_names.ReadError!cocuyo.Config {
    var buffer: [limits.resolv_conf_bytes_max]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(self.io, constants.resolv_conf_path, &buffer) catch |err| if (err == error.FileNotFound) "" else return err;
    return cocuyo.resolv_conf.parse(if (text.len == buffer.len) whole_lines(text) else text, &self.name_servers);
}

/// The lines of a cut text that have their end. Half of an address can be another address.
fn whole_lines(text: []const u8) []const u8 {
    const last = std.mem.lastIndexOfScalar(u8, text, '\n') orelse return "";
    return text[0 .. last + 1];
}

/// Keeps the servers of the families that the machine has. A container can have a name server on IPv6 in its file, and
/// no IPv6.
fn keep_reachable(servers: []cocuyo.Server, has_ipv4: bool, has_ipv6: bool) error{SocketFailed}![]const cocuyo.Server {
    var count: usize = 0;
    for (servers) |server| {
        const is_reachable = if (server.endpoint.address.family == .ipv4) has_ipv4 else has_ipv6;
        servers[count] = server;
        count += @intFromBool(is_reachable);
    }
    return if (count > 0) servers[0..count] else error.SocketFailed;
}

fn has_family(family: rotor.Address.Family) bool {
    const descriptor = rotor.sync.open_datagram(family, null, .{}) catch return false;
    rotor.sync.close_now(descriptor);
    return true;
}

/// Ends the resolver once the pool asks for no name. Its last events come before it closes its sockets.
pub fn end(self: anytype) void {
    if (self.resolver_phase == .none or !self.pool.closed()) return;
    if (self.resolver_phase == .running) self.resolver.deinit();
    self.resolver_phase = .ending;
    if (!self.resolver.stopped()) return;
    self.resolver.close();
    self.resolver_phase = .none;
}

test "a name server of a family that the machine does not have is left out" {
    const ipv4: cocuyo.Server = .{ .endpoint = .{ .address = .from_v4(@splat(1)) } };
    const ipv6: cocuyo.Server = .{ .endpoint = .{ .address = .from_v6(@splat(1)) } };
    var servers = [_]cocuyo.Server{ ipv6, ipv4, ipv6 };
    try std.testing.expectEqual(servers.len, (try keep_reachable(&servers, true, true)).len);
    try std.testing.expectEqualDeep(@as([]const cocuyo.Server, &.{ipv4}), try keep_reachable(&servers, true, false));
    try std.testing.expectError(error.SocketFailed, keep_reachable(servers[0..1], false, true));
}

test "a text that was cut keeps its whole lines alone" {
    try std.testing.expectEqualStrings("nameserver 10.0.0.1\n", whole_lines("nameserver 10.0.0.1\nnameserver 10.0.0.2"));
    try std.testing.expectEqualStrings("a\nb\n", whole_lines("a\nb\n"));
    try std.testing.expectEqualStrings("", whole_lines("nameserver 10.0.0.1"));
}
