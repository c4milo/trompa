//! The bounds of the tests of a pool.

/// The sessions of the simulated servers at one time: those of the pool, and those that it left and that still run.
pub const sessions_max: usize = 20;

/// The connections of the largest pool of a test, those with a cancel too.
pub const sockets_max: usize = 8;
pub const operations_max: usize = sockets_max * @import("pool").limits.operations_per_connection_max;

/// The stack from the end of a bench to what the test calls. The largest bench takes 9 MiB, and a program on macOS has a stack
/// of 16 MiB.
pub const stack_bytes_max: usize = 12 << 20;

/// The rounds of one test. Each one moves the time, or ends an operation.
pub const rounds_max: usize = 200_000;

/// The requests and the transactions that one program starts.
pub const program_requests_max: usize = 64;
pub const program_transactions_max: usize = 48;

/// The rows that one event can have in a test.
pub const event_rows_max: usize = 64;

/// The most bytes that the network of a test gives with one receive or takes with one send.
pub const piece_bytes_max: usize = 512;

/// The runs of a test that needs a cut at one place. About one run in four has it.
pub const cut_seeds_max: u64 = 32;

/// The longest delay of an operation, and the longest time before the server acts on a cancel. That can be after the
/// pool gave up.
pub const delay_ns_max: u64 = 20_000_000;
pub const cancel_ns_max: u64 = 5_000_000_000;

pub const servers_max: usize = 3;

/// The longest name that a test keeps, and the longest one of a table with its schema.
pub const name_bytes_max: usize = 64;
pub const table_name_bytes_max: usize = @import("connection").limits.table_name_bytes_max;

/// The rounds in which a connection starts, on a network that works.
pub const opening_steps_max: usize = 12;

/// The things that a random program does at most.
pub const program_steps_max: usize = 150;

/// The longest deadline of a random program, and the longest time between two of its calls.
pub const wait_ns_max: u64 = 90_000_000_000;
pub const think_ns_max: u64 = 10_000_000_000;

/// Each request has ended after this, and each connection is idle again.
pub const settle_ns_max: u64 = 2 * wait_ns_max;

/// A pool that closes has closed after this: the wait for its last words, and the longest delays.
pub const close_ns_max: u64 = 2_000_000_000;

/// The writes of one request.
pub const request_writes_max: usize = 2;

/// The most notices of one test: one for each thing that a random program does, and one for each channel at its end.
pub const test_notices_max: usize = 160;

/// The most events of `listen` that a record keeps between two checks.
pub const listen_events_max: usize = 16;

/// The entries of a log that a check keeps for the test that asks for them.
pub const log_entries_max: usize = 16;

/// What another database writes to the log at one time.
pub const grown_bytes_max: usize = 1000;

/// The steps of a network in which a replica says its position, with as many again.
pub const position_steps_max: usize = 40;

/// The output of a connection that shows the longest certificate of a client.
pub const certificate_output_bytes_max: usize = 16_384;
