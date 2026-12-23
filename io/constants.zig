//! The constants of the driver that are no limit: how it marks its operations in the loop.

/// The high half of each `user_data` of a driver, in ASCII: "pg". A program with two drivers on one loop gives
/// each its own.
pub const tag_default: u32 = 0x7067;

/// Where the tag, the connection and the kind of an operation are in its `user_data`.
pub const tag_shift: u6 = 32;
pub const connection_shift: u6 = 8;

/// The families of an address, in the order in which a connection tries them. RFC 6724 §2.1 prefers IPv6.
pub const families_count: usize = 2;
