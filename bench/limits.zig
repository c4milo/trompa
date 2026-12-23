//! The sizes of what a benchmark keeps.

/// The bytes that the server sends in the longest round.
pub const recording_bytes_max: usize = 65_536;

/// The reads that take them.
pub const reads_max: usize = 64;

/// The connections of the largest pool.
pub const connections_max: usize = 8;

/// The events that one turn can give.
pub const events_max: usize = 64;

/// The turns that a round can take. The key of a login takes one for each step of 256 iterations.
pub const turns_max: usize = 1024;

/// The bytes of the longest row that a decode reads.
pub const row_bytes_max: usize = 512;
