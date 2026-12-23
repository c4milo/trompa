//! The bounds of the tests of a connection.

/// The rounds that a scenario can take when each round moves one byte.
pub const rounds_max: usize = 65_536;

/// The most requests of a scenario.
pub const scenario_requests_max: usize = 8;

/// The most bytes of a stream that one seed changes.
pub const changes_max: usize = 3;

/// The output of a connection. It holds each request of a scenario at once.
pub const output_bytes_max: usize = 1024;

/// The input of a connection that only logs in.
pub const login_input_bytes_max: usize = 256;
