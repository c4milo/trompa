//! The statement that sends a NOTIFY. NOTIFY itself takes no parameter, so this calls `pg_notify` (docs/design.md §4,
//! "LISTEN and NOTIFY").
const statement = @import("statement.zig");

/// Tells each session that listens to the channel, once the transaction commits. The server takes a payload of 7999 bytes
/// at most. `pg_notify` gives `void`, which has no value, so the row holds a number.
pub const Notify = statement.Statement(
    "SELECT 1 AS sent FROM pg_notify($1, $2)",
    struct { channel: []const u8, payload: []const u8 = "" },
    struct { sent: i32 },
);
