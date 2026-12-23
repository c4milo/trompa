//! The defaults of a pool, and the sizes that follow from its parts.

pub const port: u16 = 5432;

/// The bytes of an IPv6 address. An IPv4 address has the first four.
pub const address_bytes: usize = 16;

pub const nanoseconds_per_second: u64 = 1_000_000_000;

pub const statement_timeout_ms_default: u32 = 30_000;
pub const connect_ns_default: u64 = 5 * nanoseconds_per_second;
pub const startup_ns_default: u64 = 10 * nanoseconds_per_second;
pub const cancel_wait_ns_default: u64 = 5 * nanoseconds_per_second;
pub const idle_probe_ns_default: u64 = 30 * nanoseconds_per_second;
pub const probe_wait_ns_default: u64 = 5 * nanoseconds_per_second;
pub const connection_age_ns_default: u64 = 30 * 60 * nanoseconds_per_second;
pub const backoff_ns_min_default: u64 = nanoseconds_per_second / 10;
pub const backoff_ns_max_default: u64 = 10 * nanoseconds_per_second;

/// The time of a session that no server hears of. stdx refuses zero, which a program without a clock gives.
pub const unix_seconds_unread: u64 = 1;

/// A connection lives up to a tenth less than its age, so that all of them do not end together.
pub const age_jitter_divisor: u64 = 10;
