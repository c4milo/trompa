//! The bounds of the load generator.

/// The requests that can be on their way. A later one waits in the generator, and its time runs from its planned
/// instant all the same.
pub const in_flight_max: usize = 1024;
/// The requests of one run: 200,000 a second for 20 seconds.
pub const requests_max: usize = 4_000_000;
/// The bins of the histogram: seven decades from a microsecond, 20 bins each.
pub const bins_max: usize = 140;
/// The text that the program prints.
pub const line_bytes_max: usize = 8192;
