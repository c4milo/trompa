//! What the tests of a pool have in common, beside their bounds.

/// The first bytes of a receive, which the network watches until it ends.
pub const watched_bytes: usize = 64;
pub const watched_byte: u8 = 0xa5;

/// How rare something is in a random program: once in so many times. A test also repeats itself so many times.
pub const few: usize = 4;
pub const some: usize = 12;
pub const many: usize = 60;

/// The rounds of a test in which the program takes no event.
pub const untaken_rounds: usize = 40;

/// The deadline of a request that nothing must stop, in times of `fixtures.slow_ns`.
pub const slow_times: u64 = 5;

/// The iterations of a login whose keys take a pool several turns.
pub const slow_login_iterations: u32 = 4_096;
