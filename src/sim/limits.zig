//! The bounds of the simulated server. Its scripts are short, so each buffer holds a whole test.

/// The bytes that one direction of a connection holds before the other end reads them.
pub const stream_bytes_max: usize = 65_536;

/// The most steps that the bytes of one direction can ask for: each message, and each piece of a query.
pub const steps_max: usize = 2 * stream_bytes_max;

/// The most prepared statements of a session, and the longest name of one.
pub const statements_max: usize = 32;
pub const statement_name_bytes_max: usize = 63;

/// The longest text of a login that the server builds, the digits of its count, and the shortest nonce that
/// it takes.
pub const login_text_bytes_max: usize = 1024;
pub const count_digits_max: usize = 10;
pub const nonce_bytes_least: usize = 18;

/// The most answers of a script.
pub const answers_max: usize = 64;

/// The most fields of an error that the server writes.
pub const report_text_bytes_max: usize = 256;
