//! The bounds of the simulated server. Its scripts are short, so each buffer holds a whole test.

/// The bytes that one direction of a connection holds before the other end reads them.
pub const stream_bytes_max: usize = 65_536;

/// The most steps that the bytes of one direction can ask for: each message, and each piece of a query.
pub const steps_max: usize = 2 * stream_bytes_max;

/// The most prepared statements of a session, and the longest name of one.
pub const statements_max: usize = 64;
pub const statement_name_bytes_max: usize = 63;

/// The longest text of a login that the server builds, the digits of its count, and the shortest nonce that
/// it takes.
pub const login_text_bytes_max: usize = 1024;
pub const count_digits_max: usize = 10;
pub const nonce_bytes_least: usize = 18;

/// The most answers of a script.
pub const answers_max: usize = 96;

/// The most fields of an error that the server writes.
pub const report_text_bytes_max: usize = 256;

/// The longest tag of a COPY that the server builds.
pub const tag_bytes_max: usize = 32;

/// The longest chain of a certificate that a test uses, and the memory of a chain.
pub const certificates_max: usize = 2;
pub const certificate_bytes_max: usize = 2048;

/// The memory of a handshake, and of the name that the client sends.
pub const handshake_bytes_max: usize = 20_480;
pub const server_name_bytes_max: usize = 255;

/// The most savepoints of a transaction.
pub const savepoints_max: usize = 16;

/// The most channels of a session, and the most changes and notices of one transaction.
pub const channels_max: usize = 16;

/// The most transactions of a log, and the most tables of one.
pub const transactions_max: usize = 512;
pub const tables_max: usize = 8;

/// The longest number or place in the answer to a command, and the most values of an answer.
pub const answer_digits_max: usize = 20;
pub const answer_values_max: usize = 6;

/// The longest name of a slot.
pub const slot_name_bytes_max: usize = 63;

/// The file of the history of the timelines.
pub const history_bytes_max: usize = 1024;

/// A server that replicates sends no more while its output has less than this free. A message of a test is shorter.
pub const replication_free_bytes_min: usize = 8192;

/// The most notices of a database.
pub const notices_max: usize = 1024;
