//! The constants of `trompa_rotor` that are no limit: how it marks its operations in the loop, and where it finds names.
const std = @import("std");
const trompa = @import("trompa");

/// The high half of each `user_data` of a driver, in ASCII: "pg". A program with two drivers on one loop gives
/// each its own.
pub const tag_default: u16 = 0x7067;

/// Where the tag, the connection and the kind of an operation are in its `user_data`.
pub const tag_shift: u6 = 32;
pub const connection_shift: u6 = 8;

/// The families of an address, in the order in which a connection tries them. RFC 6724 §2.1 prefers IPv6.
pub const families_count: usize = 2;

/// How long a request can take when the program does not say. An HTTP server ends its own request sooner.
pub const request_timeout_default: std.Io.Duration = .fromSeconds(30);

/// The files of hosts(5) and of resolv.conf(5).
pub const hosts_path: []const u8 = "/etc/hosts";
pub const resolv_conf_path: []const u8 = "/etc/resolv.conf";

/// What stands between the fields of a line of hosts(5). A file that another system wrote can have `\r`.
pub const hosts_separators: []const u8 = " \t\r";

/// RFC 6761 §6.3 reserves the name.
pub const localhost: []const u8 = "localhost";
/// The order is that of `families_count`.
pub const loopback_addresses = [families_count]trompa.Address{
    .{ .family = .ipv6, .bytes = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 } },
    .{ .family = .ipv4, .bytes = .{ 127, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } },
};

/// RFC 1035 §4.2.1.
pub const name_server_port: u16 = 53;
