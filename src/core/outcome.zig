//! What a request came to: whether its transaction committed, and why it failed (docs/design.md §7).

/// Whether the change of a request is in the database. `committed` and `not_committed` are said only
/// with evidence from the server.
pub const Outcome = enum {
    committed,
    not_committed,
    /// The statement ran, and its transaction is still open.
    in_transaction,
    /// The connection ended when the server could have committed. The change may be there or not.
    unknown,
};

/// Why a request failed.
pub const Cause = enum {
    /// The server sent an error.
    server,
    /// The connection failed or ended.
    connection,
    deadline,
    canceled,
    /// The server gives a parameter or a column another type than the program declares. The statement did
    /// not run.
    type_mismatch,
    /// A row is longer than a connection keeps whole. The statement did run.
    row_too_large,
    /// An earlier statement of the transaction failed.
    transaction_aborted,
    /// The script left a transaction open, which the end of the connection rolls back.
    transaction_left_open,
    /// The statement is a COPY, which trompa does not run. Its data was dropped.
    copy,
    /// A replication got a change of a table that is not in `Options.replicated`. `Failure.table` names it.
    unlisted_table,
    /// The server has no such publication, or it had none when it wrote the change. So it would pass over changes.
    no_publication,
    /// The server sets no limit to the log that it keeps for a slot, so a slot could fill its disk. A program that wants to go
    /// on sets `accept_unlimited_log`.
    unlimited_log,
    /// The server cannot send each change after the last one that the program has. The program must copy its tables again.
    slot_lost,
    /// The server broke the protocol.
    protocol,
    /// The program closed the pool.
    closed,
};
