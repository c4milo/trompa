//! The endpoints whose addresses no name server has to give: a text that is an address, a name of the file
//! `/etc/hosts`, and `localhost`. The client reads the file once, when it starts.
//!
//! cocuyo also reads such a file, and keeps each of its names. This keeps those of the endpoints alone, so a file of
//! any size needs no more memory.
const std = @import("std");
const assert = std.debug.assert;
const cocuyo = @import("cocuyo");
const trompa = @import("trompa");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const ReadError = std.Io.Dir.ReadFileError;

pub const KnownNames = struct {
    endpoints: []const trompa.Endpoint,
    /// One for each endpoint. It is empty for an address, and for a name that a name server has to find.
    found: [limits.endpoints_max]Addresses,

    const Addresses = struct {
        addresses: [limits.family_addresses_max]trompa.Address = undefined,
        count: usize = 0,

        /// An address behind the last place is dropped: the pool takes no more of a name.
        fn add(self: *Addresses, address: trompa.Address) void {
            if (self.count == self.addresses.len) return;
            self.addresses[self.count] = address;
            self.count += 1;
        }
    };

    /// `hosts_path` names the file. One that does not exist has no names.
    pub fn read(self: *KnownNames, io: std.Io, endpoints: []const trompa.Endpoint, hosts_path: []const u8) ReadError!void {
        assert(endpoints.len <= self.found.len);
        self.endpoints = endpoints;
        self.found = @splat(.{});
        for (endpoints, self.found[0..endpoints.len]) |*endpoint, *found| {
            if (endpoint.host != .name) continue;
            if (cocuyo.Address.parse(endpoint.host.name)) |address| found.add(address_of(&address));
        }
        if (self.has_unknown()) try self.read_hosts(io, hosts_path);
        self.add_localhost();
    }

    /// Whether an endpoint is a name that a name server has to find.
    pub fn has_unknown(self: *const KnownNames) bool {
        for (self.endpoints, self.found[0..self.endpoints.len]) |*endpoint, *found| {
            if (endpoint.host == .name and found.count == 0) return true;
        }
        return false;
    }

    /// The addresses of a name of an endpoint, or null when it is not known here.
    pub fn find(self: *const KnownNames, name: []const u8) ?[]const trompa.Address {
        for (self.endpoints, self.found[0..self.endpoints.len]) |*endpoint, *found| {
            if (found.count > 0 and std.ascii.eqlIgnoreCase(endpoint.host.name, name)) return found.addresses[0..found.count];
        }
        return null;
    }

    fn read_hosts(self: *KnownNames, io: std.Io, path: []const u8) ReadError!void {
        const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| return if (err == error.FileNotFound) {} else err;
        defer file.close(io);
        var buffer: [limits.hosts_line_bytes_max]u8 = undefined;
        var reader = file.reader(io, &buffer);
        for (0..limits.hosts_lines_max) |_| self.read_line(try next_line(&reader) orelse return);
    }

    /// Reads one line of hosts(5): an address, its names, and a comment behind `#`.
    fn read_line(self: *KnownNames, line: []const u8) void {
        const end = std.mem.indexOfScalar(u8, line, '#') orelse line.len;
        var fields = std.mem.tokenizeAny(u8, line[0..end], constants.hosts_separators);
        const address = cocuyo.Address.parse(fields.next() orelse return) orelse return;
        while (fields.next()) |name| self.keep(name, address_of(&address));
    }

    fn keep(self: *KnownNames, name: []const u8, address: trompa.Address) void {
        for (self.endpoints, self.found[0..self.endpoints.len]) |*endpoint, *found| {
            if (endpoint.host == .name and std.ascii.eqlIgnoreCase(endpoint.host.name, name)) found.add(address);
        }
    }

    /// RFC 6761 §6.3: a library gives the loopback for `localhost`, and asks no name server.
    fn add_localhost(self: *KnownNames) void {
        for (self.endpoints, self.found[0..self.endpoints.len]) |*endpoint, *found| {
            if (endpoint.host != .name or found.count > 0 or !is_localhost(endpoint.host.name)) continue;
            for (constants.loopback_addresses) |address| found.add(address);
        }
    }
};

/// The next line of a file, or null at the end. One that is too long comes back empty.
fn next_line(reader: *std.Io.File.Reader) ReadError!?[]const u8 {
    return reader.interface.takeDelimiter('\n') catch |err| switch (err) {
        error.ReadFailed => reader.err.?,
        error.StreamTooLong => {
            _ = reader.interface.discardDelimiterInclusive('\n') catch |failure| return if (failure == error.EndOfStream) null else reader.err.?;
            return "";
        },
    };
}

fn is_localhost(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, constants.localhost) or std.ascii.endsWithIgnoreCase(name, "." ++ constants.localhost);
}

fn address_of(address: *const cocuyo.Address) trompa.Address {
    return .{ .family = if (address.family == .ipv4) .ipv4 else .ipv6, .bytes = address.octets };
}

// Tests.

const testing = std.testing;

/// A name server is asked for the last one alone.
const names = [_]trompa.Endpoint{
    .{ .host = .{ .name = "10.0.0.5" } },
    .{ .host = .{ .name = "::1" } },
    .{ .host = .{ .name = "DB.test" } },
    .{ .host = .{ .name = "localhost" } },
    .{ .host = .{ .address = constants.loopback_addresses[0] } },
    .{ .host = .{ .name = "app.localhost" } },
    .{ .host = .{ .name = "other.test" } },
};

fn write_hosts(directory: *std.testing.TmpDir, text: []const u8, path: *[limits.hosts_line_bytes_max]u8) ![]const u8 {
    try directory.dir.writeFile(testing.io, .{ .sub_path = "hosts", .data = text });
    return path[0..try directory.dir.realPathFile(testing.io, "hosts", path)];
}

/// Each address is 10.0.0.x, with x of `last_bytes`.
fn expect_ipv4(known: *const KnownNames, name: []const u8, last_bytes: []const u8) !void {
    const addresses = known.find(name) orelse return error.UnknownName;
    try testing.expectEqual(last_bytes.len, addresses.len);
    for (addresses, last_bytes) |*address, last| {
        try testing.expectEqual(.ipv4, address.family);
        const start = "\x0a\x00\x00".* ++ .{last};
        try testing.expectEqualSlices(u8, &start, address.bytes[0..start.len]);
    }
}

test "a text that is an address, a name of the file and localhost need no name server" {
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    var path: [limits.hosts_line_bytes_max]u8 = undefined;
    const text = "# 10.0.0.1 db.test\n\n10.0.0.2\tdb.test\r\nno-address db.test\nfe80::1%lo0 db.test\n" ++
        "10.0.0.3 " ++ "x" ** limits.hosts_line_bytes_max ++ " db.test\n10.0.0.4 first.test Db.Test # other.test\n10.0.0.6 db.test";
    var known: KnownNames = undefined;
    try known.read(testing.io, &names, try write_hosts(&directory, text, &path));
    try expect_ipv4(&known, "10.0.0.5", &.{5});
    try testing.expectEqual(constants.loopback_addresses[0], known.find("::1").?[0]);
    try expect_ipv4(&known, "db.TEST", &.{ 2, 4, 6 });
    for ([_][]const u8{ "localhost", "app.localhost" }) |name| {
        try testing.expectEqualSlices(trompa.Address, &constants.loopback_addresses, known.find(name).?);
    }
    try testing.expectEqual(null, known.find("other.test"));
    try testing.expectEqual(null, known.find("first.test"));
    try testing.expect(known.has_unknown());
}

test "the file says what localhost is, and a name has as many addresses as the pool takes" {
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    var path: [limits.hosts_line_bytes_max]u8 = undefined;
    const text = "10.0.0.9 localhost\n" ++ "10.0.0.8 db.test\n" ** (limits.family_addresses_max + 1);
    var known: KnownNames = undefined;
    try known.read(testing.io, names[2..4], try write_hosts(&directory, text, &path));
    try expect_ipv4(&known, "localhost", &.{9});
    try expect_ipv4(&known, "db.test", &(.{8} ** limits.family_addresses_max));
    try testing.expect(!known.has_unknown());
}

test "a machine with no hosts file has no names of it" {
    var known: KnownNames = undefined;
    try known.read(testing.io, names[2..5], "/no/such/file");
    try testing.expectEqual(null, known.find("db.test"));
    try testing.expectEqualSlices(trompa.Address, &constants.loopback_addresses, known.find("LOCALHOST").?);
    try testing.expect(known.has_unknown());
    try testing.expectError(error.IsDir, known.read(testing.io, names[2..5], "/"));
}
