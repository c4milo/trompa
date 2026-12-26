//! The bounds of the tests of a connection.

/// The rounds that a scenario can take when each round moves one byte.
pub const rounds_max: usize = 65_536;

/// The most requests of a scenario.
pub const scenario_requests_max: usize = 8;

/// The most bytes of a stream that one seed changes.
pub const changes_max: usize = 3;

/// The output of a connection. It holds each request of a scenario at once.
pub const output_bytes_max: usize = 1024;

/// The same over TLS, where it also holds the first message of a handshake.
pub const tls_output_bytes_max: usize = 4096;

/// The same for a client that shows a certificate.
pub const certificate_output_bytes_max: usize = 16_384;

/// The input of a connection that only logs in.
pub const login_input_bytes_max: usize = 256;

/// The certificate of the root that the tests trust.
pub const root_bytes_max: usize = 1024;

/// The most times that a client says how far it is while nothing moves.
pub const statuses_max: usize = 256;

/// The rows of a table that a program copies, and the longest text of one.
pub const replicated_rows_max: usize = 8;
pub const replicated_text_bytes_max: usize = 8;

/// The connections of one replication. The first one can be lost.
pub const sessions_max: usize = 4;

/// The longest statement of `named_fixtures.zig` with the query that names its types. Both go out together.
pub const named_statement_bytes_max: usize = 200;

/// The tables that a program learns from its server. Each one comes once in a session.
pub const described_tables_max: usize = 4;
