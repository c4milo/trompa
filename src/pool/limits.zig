//! The bounds of a pool (docs/design.md §12). `Options` and `Config` have the limits that a program sets.

/// The most connections of a pool, and the most of them that log in at one time.
pub const connections_max: usize = 64;

/// The most connections that carry a cancel at one time.
pub const cancels_max: usize = 8;

/// The most requests that a pool holds. It bounds the queue.
pub const requests_max: usize = 4096;

pub const endpoints_max: usize = 8;

/// The most addresses of one name that a connection tries. cocuyo gives no more.
pub const addresses_max: usize = 16;

/// The longest DNS name in text (RFC 1035 §2.3.4, less the length and the root).
pub const host_bytes_max: usize = 253;

/// The longest BEGIN with each of its options.
pub const begin_bytes_max: usize = 80;

/// What one connection waits for at one time: a receive, a send and a close.
pub const operations_per_connection_max: usize = 3;

/// How long the last words of a connection can wait for the socket.
pub const farewell_ns_max: u64 = 1_000_000_000;

/// The requests that a connection has at one time: the statements of a transaction, and its end.
pub const connection_requests_max: usize = 2;

/// The most times that the wait before a new try doubles. The bound of the wait stops it earlier.
pub const backoff_doublings_max: u32 = 32;

/// What a connection that carries a cancel receives and sends: its handshake, one short message, and an error.
pub const cancel_message_bytes_max: usize = 1024;
