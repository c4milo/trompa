//! The defaults of a pool, and the sizes that follow from its parts.

pub const port: u16 = 5432;

/// The digits of a port or of a time in a URL, and those after its percent signs.
pub const decimal_base: u8 = 10;
pub const hexadecimal_base: u8 = 16;

pub const nanoseconds_per_second: u64 = 1_000_000_000;
pub const nanoseconds_per_millisecond: u64 = 1_000_000;

pub const statement_timeout_ms_default: u32 = 30_000;
pub const connect_ns_default: u64 = 5 * nanoseconds_per_second;
pub const startup_ns_default: u64 = 10 * nanoseconds_per_second;
pub const cancel_wait_ns_default: u64 = 5 * nanoseconds_per_second;
pub const idle_probe_ns_default: u64 = 30 * nanoseconds_per_second;
pub const probe_wait_ns_default: u64 = 5 * nanoseconds_per_second;
pub const connection_age_ns_default: u64 = 30 * 60 * nanoseconds_per_second;
pub const backoff_ns_min_default: u64 = nanoseconds_per_second / 10;
pub const backoff_ns_max_default: u64 = 10 * nanoseconds_per_second;

/// How often the pool tells the server of a replication how far the program is. This keeps a slot whose tables are quiet from
/// holding back the log.
pub const replication_status_ns: u64 = 10 * nanoseconds_per_second;
/// The server can say nothing while it reads a long transaction of other tables. PostgreSQL's own `wal_receiver_timeout` has
/// the same default.
pub const replication_timeout_ns_default: u64 = 60 * nanoseconds_per_second;
/// The log has an entry when a slot keeps more than one part in so many of what the server allows.
pub const replication_late_divisor: u64 = 2;

pub const microseconds_per_second: i64 = 1_000_000;
/// The clock of PostgreSQL starts on 2000-01-01.
pub const unix_seconds_of_2000: i64 = 946_684_800;

/// The time of a session that no server learns of. stdx refuses zero, which a program without a clock gives.
pub const unix_seconds_unread: u64 = 1;

/// A connection lives up to a tenth less than its age, so that all of them do not end together.
pub const age_jitter_divisor: u64 = 10;

/// The bytes between two buffers of a kind. Without them, buffers whose size is a power of two begin at the same place of the
/// processor's cache, and push each other out of it. The first lines of a buffer are the ones that each request uses.
pub const buffer_gap_bytes: usize = 192;
