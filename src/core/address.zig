//! An IP address, for an endpoint and for a value of the type `inet`.
const constants = @import("constants.zig");

pub const Address = struct {
    family: enum { ipv4, ipv6 },
    /// In the order of the network. An IPv4 address has the first four.
    bytes: [constants.address_bytes]u8,
};
