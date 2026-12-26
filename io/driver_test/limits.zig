//! The bounds of the tests of the driver.
const fixtures = @import("fixtures.zig");
const loopback = @import("loopback");

/// Each part of a test has space in the loop for all that it can have there.
pub const operations_max: u32 = fixtures.Driver.loop_operations + fixtures.Resolver.loop_operations + loopback.limits.server_operations_max + loopback.limits.name_server_operations_max;

pub const events_per_tick_max: usize = 64;

/// The rounds of a test, and the longest wait of one. A test that needs more is stuck.
pub const ticks_max: usize = 2000;
pub const tick_ns_max: u64 = 20_000_000;
/// The same for a test with two loops in one thread. While one of them waits, the other one stands still.
pub const second_loop_ns_max: u64 = 200_000;

/// The descriptors that a test looks at to see that each one is closed. No test has as many.
pub const descriptors_max: usize = 64;

/// The path of the directory that a test makes for its Unix socket.
pub const directory_bytes_max: usize = 64;

/// What one end of a pair of sockets receives at most.
pub const pair_bytes_max: usize = 4;
/// What the pool of a receive test has space for.
pub const link_bytes_max: usize = 5000;
/// The sends that fill a socket, and the parts in which its other end reads them.
pub const stream_parts_max: usize = 100_000;
/// An accept, a receive and a close.
pub const link_operations_max: u32 = 4;
/// The pollers of a reactor, by rotor's own limit.
pub const pollers_max: usize = 32;
