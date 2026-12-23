//! A recorded conversation of a client and PostgreSQL. `tools/record_conversations.py` writes
//! `recorded_requests.zig`, `recorded_copies.zig` and `recorded_waits.zig`, which hold a list of these.

pub const Conversation = struct {
    name: []const u8,
    /// How the statement or the commit that waits comes to its end.
    wait: Wait = .none,
    /// The bytes of the client. Each part ends where trompa waits for the server.
    client: []const []const u8,
    /// What the server sent after its first "ReadyForQuery".
    server: []const u8,
    /// Whether the table holds the row of `INSERT INTO item VALUES (3, 'three')` at the end.
    has_row: bool,

    pub const Wait = enum {
        none,
        timeout,
        canceled,
        standby_canceled,
        /// A cancel comes behind the first part, while a COPY waits for data.
        copy_canceled,
    };
};
