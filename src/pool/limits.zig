//! The bounds of a pool (docs/design.md §12). `Options` and `Config` have the limits that a program sets.

const connection_limits = @import("connection").limits;

/// The most connections of a pool, with those to replicas, and the most of them that log in at one time.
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

/// The longest path of a Unix socket. macOS takes 104 bytes with the zero byte at the end, and Linux takes 108.
pub const socket_path_bytes_max: usize = 103;

/// The longest BEGIN with each of its options.
pub const begin_bytes_max: usize = 80;

/// The most transactions that can be open inside a transaction, each inside the one before it.
pub const nested_transactions_max: usize = connection_limits.savepoints_max;

/// What one connection waits for at one time: a receive, a send and a close.
pub const operations_per_connection_max: usize = 3;

/// How long the last words of a connection can wait for the socket.
pub const terminate_ns_max: u64 = 1_000_000_000;

/// The requests that a connection has at one time: the statements of a transaction, its end, and then one that asks for the
/// server's position. A request that is a transaction of its own can have one of those before it too.
pub const connection_requests_max: usize = 3;

/// The most times that the wait before a new try doubles. The bound of the wait stops it earlier.
pub const backoff_doublings_max: u32 = 32;

/// What a connection that carries a cancel receives and sends: its handshake, one short message, and an error.
pub const cancel_message_bytes_max: usize = 1024;

/// The sockets of the largest pool: its connections, the one that receives notifications, the one of a replication, and those
/// that carry a cancel.
pub const sockets_max: usize = connections_max + 2 + cancels_max;

/// The longest name of a channel: `NAMEDATALEN` of PostgreSQL's pg_config_manual.h, less its zero byte.
pub const channel_bytes_max: usize = 63;

/// A name, and then `UNLISTEN` with the name in quotes, when each byte of it is a quote.
pub const channel_request_bytes_max: usize = channel_bytes_max + "UNLISTEN \"\"".len + 2 * channel_bytes_max;

/// The body of the longest NotificationResponse: the process, the channel and the payload, each text with its zero
/// byte. `NOTIFY_PAYLOAD_MAX_LENGTH` of PostgreSQL's async.c is 8,000, and a payload is shorter than that.
pub const notification_bytes_max: usize = 4 + (channel_bytes_max + 1) + 8000;

/// The longest token. PostgreSQL takes 65,535 bytes in one message of a login: `PG_MAX_AUTH_TOKEN_LENGTH` of auth.h.
pub const token_bytes_max: usize = 65_535 - connection_limits.token_overhead_bytes_max;

/// The certificates of the client: the one that new handshakes show, and the one before it.
pub const identities_max: usize = 2;

/// The most entries that the log of a pool holds.
pub const log_entries_max: usize = 4096;

/// What an entry keeps of a message of the server. PostgreSQL's own messages are shorter, unless they quote a value.
pub const log_message_bytes_max: usize = 256;
