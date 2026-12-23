//! The bounds of trompa's side of the comparison.

/// Each program of the comparison has as many. It is more than the server's cores, so the server always has work.
pub const connections_max: usize = 16;
/// The requests that the load generator can have on their way. It is `in_flight_max` of ../load/limits.zig.
pub const requests_max: usize = 1024;
/// The statements of a batch: the most that trompa takes in one.
pub const batch_statements_max: usize = 16;
/// The ticks that the connections can take to open.
pub const ticks_max: usize = 100_000;
/// The line that the program prints.
pub const line_bytes_max: usize = 128;
/// The events that the program takes in one tick.
pub const events_per_tick_max: usize = 64;
