//! The bounds that one connection holds (docs/design.md §12).

/// The most statements that a program can declare. A connection keeps one bit for each.
pub const statements_max: usize = 256;

/// The most statements of a batch. It bounds the results that one request waits for.
pub const batch_statements_max: usize = 16;

/// The most transactions that can be open inside a transaction. Each of them is a savepoint. PostgreSQL has no such limit, but
/// each one takes memory of the server, and a program that has more is probably in a loop.
pub const savepoints_max: usize = 8;

/// What can go out before the first statement: BEGIN and the savepoints.
pub const begins_max: usize = savepoints_max + 1;

/// The passes that write a whole request: BEGIN and each SAVEPOINT, each statement twice, each Sync, and the end of each
/// list.
pub const write_steps_max: usize = begins_max + 2 * batch_statements_max + 7;

/// What a statement needs of the output beside its SQL and its parameters: the tags, the lengths, the
/// names, the counts and the formats of five messages, and the type of each parameter.
pub const statement_overhead_bytes_max: usize = 512;

/// The most requests that a connection has sent or will send. Only a transaction has more than one: its
/// statements go out together, and then its commit.
pub const requests_max: usize = 32;

/// The longest text that is kept of each field of a server's error. The rest is cut.
pub const error_field_bytes_max: usize = 512;

/// What the message of a login with a token has beside the token: the tag, the length, the name of the mechanism, and what
/// RFC 7628 §3.1 puts around the token.
pub const token_overhead_bytes_max: usize = 64;

/// What is kept of the JSON in which a server says which token it wants. The rest is cut.
pub const token_demand_bytes_max: usize = 512;

/// The bytes of a character of UTF-8 after its first.
pub const continuation_bytes_max: usize = 3;

/// The most settings that a program gives to its sessions.
pub const session_settings_max: usize = 16;

/// The most settings that a startup message has beside those of the program: the user, the database, the options, the
/// encoding, the name of the application, the timeout and the kind of a replication.
pub const settings_max: usize = 7;

/// The digits of a timeout in milliseconds, which is a `u32`.
pub const timeout_digits_max: usize = 10;

/// The longest name of a slot, of a publication, of a schema or of a table: NAMEDATALEN of PostgreSQL, less the zero byte.
pub const name_bytes_max: usize = 63;

/// The longest command that starts a replication. A name can have a second byte for each of its own.
pub const replication_command_bytes_max: usize = 1024;

/// A name with its schema.
pub const table_name_bytes_max: usize = 2 * name_bytes_max + 1;

/// The longest text of a position, which has two halves of eight digits. A timeline is shorter.
pub const position_digits_max: usize = 17;
