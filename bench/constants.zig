//! What a benchmark measures, and how often.

pub const picoseconds_per_nanosecond: u64 = 1000;

/// The samples of each case. The count is odd, so the median is one of them.
pub const samples_count: usize = 21;

/// How long the program spins before the first case, so that the machine has done with what ran before.
pub const settle_ns: u64 = 1_000_000_000;

/// The width of the column with the names.
pub const name_columns: usize = 20;

/// The time that a round has, on the clock that the benchmark gives the pool. It never passes.
pub const deadline_ns: u64 = 1_000_000_000;

/// The rows of `query-100-rows`, and their columns.
pub const rows_count: usize = 100;

/// The rows of `load-500-rows`.
pub const load_rows_count: usize = 500;

/// The elements of each array.
pub const elements_count: usize = 8;

/// Where a row whose only column is an array has the type of the elements: behind the tag, the length of the message, the
/// count of the columns, the length of the array, the count of its dimensions and its flags.
pub const element_type_start: usize = 1 + 4 + 2 + 4 + 4 + 4;

/// The iterations that PostgreSQL uses for a password by default.
pub const password_iterations: u32 = 4096;
