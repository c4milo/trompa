//! An `inet` or a `cidr`: an IP address and the length of its network's prefix. A `cidr` is a network, so PostgreSQL
//! refuses one with a bit after the prefix. PostgreSQL's source has the form, in src/backend/utils/adt/network.c,
//! `network_send` and `network_recv`.
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");

pub const Inet = struct {
    address: core.Address,
    /// 32 at most for IPv4, and 128 for IPv6. That most is a single host.
    prefix_bits: u8,

    pub const Error = error{InetPrefixTooLong};

    pub fn host(address: core.Address) Inet {
        return .{ .address = address, .prefix_bits = bits_max(address.family) };
    }

    pub fn parse(bytes: []const u8) core.Reader.Error!Inet {
        var reader = core.Reader.init(bytes);
        const family: Family = switch (try reader.int(u8)) {
            constants.inet_family_ipv4 => .ipv4,
            constants.inet_family_ipv6 => .ipv6,
            else => return error.Malformed,
        };
        const prefix_bits = try reader.int(u8);
        _ = try reader.int(u8); // Whether the type is `cidr`, which the type of the column says too.
        const len = try reader.int(u8);
        if (len != address_len(family) or prefix_bits > bits_max(family)) return error.Malformed;
        var inet: Inet = .{ .address = .{ .family = family, .bytes = @splat(0) }, .prefix_bits = prefix_bits };
        @memcpy(inet.address.bytes[0..len], try reader.take(len));
        try reader.finish();
        return inet;
    }

    /// Writes the length of the value, then its bytes. A write that fails writes nothing.
    pub fn write(self: *const Inet, writer: *core.Writer) (core.Writer.Error || Error)!void {
        const family = self.address.family;
        if (self.prefix_bits > bits_max(family)) return error.InetPrefixTooLong;
        const start = writer.index;
        errdefer writer.index = start;
        const len = address_len(family);
        try writer.int(i32, @intCast(constants.inet_header_bytes + len));
        try writer.int(u8, if (family == .ipv4) constants.inet_family_ipv4 else constants.inet_family_ipv6);
        try writer.int(u8, self.prefix_bits);
        try writer.int(u8, constants.inet_is_not_cidr); // PostgreSQL takes the type of the parameter instead.
        try writer.int(u8, @intCast(len));
        try writer.put(self.address.bytes[0..len]);
    }
};

const Family = @FieldType(core.Address, "family");

fn address_len(family: Family) usize {
    return if (family == .ipv4) core.constants.address_ipv4_bytes else core.constants.address_bytes;
}

fn bits_max(family: Family) u8 {
    return @intCast(address_len(family) * @bitSizeOf(u8));
}

// Tests. The bytes come from `inet_send` and `cidr_send` of PostgreSQL 18.

const testing = std.testing;
const longest_bytes: usize = 32;

fn ipv4(bytes: [core.constants.address_ipv4_bytes]u8) core.Address {
    var address: core.Address = .{ .family = .ipv4, .bytes = @splat(0) };
    address.bytes[0..bytes.len].* = bytes;
    return address;
}

test "an address reads from the bytes that PostgreSQL gives it" {
    const ipv6: core.Address = .{ .family = .ipv6, .bytes = "\x20\x01\x0d\xb8".* ++ .{0} ** 11 ++ .{0xff} };
    const samples = [_]struct { Inet, []const u8 }{
        .{ .host(ipv4(.{ 192, 168, 1, 5 })), "\x02\x20\x00\x04\xc0\xa8\x01\x05" },
        .{ .{ .address = ipv4(.{ 192, 168, 1, 5 }), .prefix_bits = 24 }, "\x02\x18\x00\x04\xc0\xa8\x01\x05" },
        .{ .{ .address = ipv6, .prefix_bits = 64 }, "\x03\x40\x00\x10\x20\x01\x0d\xb8" ++ "\x00" ** 11 ++ "\xff" },
        .{ .{ .address = ipv4(.{ 0, 0, 0, 0 }), .prefix_bits = 0 }, "\x02\x00\x00\x04\x00\x00\x00\x00" },
    };
    for (samples) |sample| {
        try testing.expectEqual(sample[0], try Inet.parse(sample[1]));
        var buffer: [longest_bytes]u8 = undefined;
        var writer = core.Writer.init(&buffer);
        try sample[0].write(&writer);
        try testing.expectEqualSlices(u8, sample[1], writer.written()[@sizeOf(i32)..]);
    }
    const network = try Inet.parse("\x02\x18\x01\x04\xc0\xa8\x01\x00");
    try testing.expectEqual(Inet{ .address = ipv4(.{ 192, 168, 1, 0 }), .prefix_bits = 24 }, network);
}

test "an address that breaks its form is malformed" {
    const faults = [_][]const u8{
        "",
        "\x01\x20\x00\x04\xc0\xa8\x01\x05",
        "\x02\x21\x00\x04\xc0\xa8\x01\x05",
        "\x02\x20\x00\x05\xc0\xa8\x01\x05\x00",
        "\x02\x20\x00\x04\xc0\xa8\x01",
        "\x02\x20\x00\x04\xc0\xa8\x01\x05\x00",
        "\x03\x20\x00\x04\xc0\xa8\x01\x05",
        "\x03\x81\x00\x10" ++ "\x00" ** 16,
    };
    for (faults) |bytes| try testing.expectError(error.Malformed, Inet.parse(bytes));
}

test "a prefix that is longer than the address is refused, and nothing is written" {
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try testing.expectError(error.InetPrefixTooLong, (Inet{ .address = ipv4(.{ 1, 2, 3, 4 }), .prefix_bits = 33 }).write(&writer));
    try testing.expectError(error.InetPrefixTooLong, (Inet{ .address = .{ .family = .ipv6, .bytes = @splat(0) }, .prefix_bits = 129 }).write(&writer));
    try testing.expectEqual(@as(usize, 0), writer.index);
}
