//! The constants of the tests of the driver that are no limit.
const loopback = @import("loopback");
const trompa = @import("trompa");

/// The ring of a loop with one operation. On io_uring a close takes two entries of it.
pub const small_ring_entries: u16 = 8;

/// A request that a test does not wait for ends after this.
pub const request_ns: u64 = 5_000_000_000;

/// What `fixtures.Select` gives.
pub const item_ids = [_]i64{ 1, 2 };

pub const address_bytes: usize = @typeInfo(@FieldType(trompa.Address, "bytes")).array.len;
pub const loopback_ipv4: trompa.Address = .{ .family = .ipv4, .bytes = loopback.constants.loopback_ipv4 ++ .{0} ** (address_bytes - loopback.constants.loopback_ipv4.len) };
pub const loopback_ipv6: trompa.Address = .{ .family = .ipv6, .bytes = loopback.constants.loopback_ipv6 };

/// The tag of a second client on one loop.
pub const other_tag: u16 = 0x7068;

/// The sizes of a client. It has fewer places for requests than a test submits in all.
pub const client_connections: usize = 2;
pub const client_requests: usize = 4;

/// A server, and in some tests its replica.
pub const servers_count: u32 = 2;

/// The rounds of the loop in which nothing must come.
pub const quiet_ticks: usize = 20;

/// The session that notifies, as the server names it.
pub const other_process: u32 = 99;
