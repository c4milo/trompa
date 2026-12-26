//! What a program gives a pool and gets from it (docs/design.md §4).
const connection = @import("connection");
const core = @import("core");
const ConnectFailure = @import("pool_status.zig").ConnectFailure;
const Rows = @import("rows.zig").Rows;
const Position = core.Position;
const ServerError = connection.ServerError;

/// Names one request, and no other one later.
pub const Handle = enum(u64) { none = 0, _ };

/// Names one transaction, from `begin` to the call that ends it: `commit`, `rollback` or `abandon`.
pub const Transaction = enum(u64) { none = 0, _ };

/// When the pool reads the next rows of a request.
pub const Flow = enum {
    /// As soon as the program has taken the event with those before.
    automatic,
    /// After the program calls `more`.
    manual,
};

/// What a server is for its clients. The primary takes writes. A replica applies the log of the primary, so it can be late,
/// and it only reads.
pub const ServerRole = enum { primary, replica };

pub const RequestOptions = struct {
    /// The caller's own value, which each event of the request carries.
    token: u64 = 0,
    /// On the clock of `Now.monotonic_ns`. It covers the queue, the connection and the server.
    deadline_ns: u64,
    flow: Flow = .automatic,
    /// Which server runs the request. A write on a replica fails. When no replica works, `Config.without_replica` says who
    /// answers. In a transaction, the server is the one of `begin`.
    server: ServerRole = .primary,
    /// The request must see each change before this place in the log. A replica that is not there yet does not answer, and
    /// the primary does. In a transaction, the place is the one of `begin`.
    after: ?Position = null,
    /// Whether `Done.position` says where the server was after the request. It is for a commit, and for a request that is a
    /// transaction of its own.
    wants_position: bool = false,
};

pub const CopyOptions = struct {
    token: u64 = 0,
    /// On the clock of `Now.monotonic_ns`. It also covers the time in which the program makes its data.
    deadline_ns: u64,
    /// With `manual`, the next `copy_writable` or `copy_data` event comes after the program calls `more`.
    flow: Flow = .automatic,
    /// Which server runs the COPY, when it has a transaction of its own. A replica gives data, and it takes none.
    server: ServerRole = .primary,
    /// The transaction that the COPY belongs to. With `none`, it is a transaction of its own.
    transaction: Transaction = .none,

    pub fn request(self: *const CopyOptions) RequestOptions {
        return .{ .token = self.token, .deadline_ns = self.deadline_ns, .flow = self.flow, .server = self.server };
    }
};

pub const ListenOptions = struct {
    /// The caller's own value, which each event of the channel carries.
    token: u64 = 0,
};

pub const ReplicateOptions = struct {
    /// The slot, which `make_slot` or `pg_create_logical_replication_slot` made with the plugin `pgoutput`.
    slot: []const u8,
    /// The publication, which `CREATE PUBLICATION` made before the slot. Its tables are those of `Options.replicated`, or any with
    /// `Options.replicates_any_table`.
    publication: []const u8,
    /// The position of the last commit that the program stored. Null for a program that has stored none.
    after: ?Position = null,
    /// Whether to go on when the server sets no limit to the log that a slot keeps. Then its disk can fill up while the
    /// program is away.
    accept_unlimited_log: bool = false,
    /// The caller's own value, which each event of the replication carries.
    token: u64 = 0,
};

pub const MakeSlotOptions = struct {
    /// The name of the slot, which the server does not have yet.
    slot: []const u8,
    /// The publication that the program replicates later. It must be there before the slot.
    publication: []const u8,
    /// When it passes before the slot is made, the request ends. The server waits for each transaction that writes when it makes a
    /// slot, so a long one holds it back.
    deadline_ns: u64,
    /// The same as that of `ReplicateOptions`.
    accept_unlimited_log: bool = false,
    token: u64 = 0,
};

pub const BeginOptions = struct {
    /// When it passes, the pool rolls the transaction back.
    deadline_ns: u64,
    /// Which server runs the transaction. One for a replica only reads, also when the primary runs it.
    server: ServerRole = .primary,
    /// The transaction must see each change before this place in the log. The pool asks a replica for its place first,
    /// which is one more round trip.
    after: ?Position = null,
    isolation: enum { default, read_committed, repeatable_read, serializable } = .default,
    is_read_only: bool = false,
    /// With `serializable` and `is_read_only`, the transaction waits for a snapshot that cannot fail.
    is_deferrable: bool = false,

    /// Writes the BEGIN that the server gets.
    pub fn write(self: *const BeginOptions, writer: *core.Writer) core.Writer.Error!void {
        try writer.put("BEGIN");
        try writer.put(switch (self.isolation) {
            .default => "",
            .read_committed => " ISOLATION LEVEL READ COMMITTED",
            .repeatable_read => " ISOLATION LEVEL REPEATABLE READ",
            .serializable => " ISOLATION LEVEL SERIALIZABLE",
        });
        if (self.only_reads()) try writer.put(" READ ONLY");
        if (self.is_deferrable) try writer.put(" DEFERRABLE");
    }

    pub fn only_reads(self: *const BeginOptions) bool {
        return self.is_read_only or self.server == .replica;
    }
};

/// The time that the caller read last. `unix_seconds` is for the dates of certificates alone.
pub const Now = struct { monotonic_ns: u64, unix_seconds: u64 };

/// Each slice in an event is valid until the next `take`.
pub const Event = struct {
    handle: Handle,
    token: u64,
    kind: Kind,

    pub const Kind = union(enum) {
        rows: *Rows,
        /// A COPY takes data of the program now: the send buffer of its connection has free space.
        copy_writable: *connection.CopyWriter,
        /// A COPY gives data of the server.
        copy_data: *connection.CopyReader,
        /// The program receives its channel from now on. It comes again after each reconnect, and what happened before
        /// that has no event.
        listening,
        /// A NOTIFY on the channel.
        notification: *connection.Notification,
        /// The changes of the replication come from now on. It comes again after each reconnect, and then the program drops
        /// each change that it has not stored, because the server sends that one again.
        replicating,
        /// The slot of `make_slot` is there. A transaction with the isolation `repeatable_read` whose first statement is
        /// `SET TRANSACTION SNAPSHOT '<snapshot>'` sees the database as it is at `position`. `replicate` starts there with
        /// `after = position`.
        slot_made: SlotMade,
        /// One change of a table, or the start or the end of its transaction.
        change: *const connection.Change,
        done: Done,
        failed: Failure,
        /// The pool needs a password or a token to log in, and the program answers with `set_password` or `set_token`
        /// when it has one. The event belongs to no request, and it comes once for each time that the pool needs one.
        credential_wanted,
    };
};

pub const SlotMade = struct {
    position: Position,
    /// The name of the snapshot. It holds only capital hexadecimal digits and `-`. It is valid until the next `make_slot` or
    /// `replicate`.
    snapshot: []const u8,
};

/// What a trace needs of one request. Each time is on the clock of `Now.monotonic_ns`. The pool reads the next answer once
/// the program has taken the event before it, so a program that is slow with its events is in these times too.
pub const Span = struct {
    /// The SQL of the request, and of a batch that of its first statement. It never has the value of a parameter. SQL
    /// that the program wrote with a value in its text has that value.
    sql: []const u8 = "",
    /// How many statements a batch has. Each other request counts as one.
    statement_count: u8 = 1,
    submitted_ns: u64 = 0,
    /// When a connection took the request. Null: none did, so the server never saw it.
    sent_ns: ?u64 = null,
    /// When the pool read the first rows, the first data, or the end. Null: the server gave no answer to it.
    answered_ns: ?u64 = null,
    ended_ns: u64 = 0,
    /// The rows that the server counted: those that it sent, or those that it changed. Zero after a failure.
    rows: u64 = 0,
    /// The place in `Config.endpoints` of the server that had the request.
    endpoint: ?u8 = null,
    /// What that server was when it got the request.
    server: ?ServerRole = null,
    /// The process of that server, which the server's own log names too.
    process_id: ?u32 = null,
};

pub const Done = struct {
    outcome: core.Outcome,
    rows_affected: u64,
    /// The last warning of the server. It can say that a commit is on no standby.
    warning: ?*const ServerError,
    /// Where the server was in its log after the request, when `RequestOptions.wants_position` asks for it. The change of
    /// the request is before that place. Null when the server did not say it, or when there is a warning.
    position: ?Position = null,
    span: *const Span,
};

pub const Failure = struct {
    cause: core.Cause,
    outcome: core.Outcome,
    /// What the server said, when `cause` is `server` or `transaction_aborted`.
    server: ?*const ServerError,
    /// The table that ended a replication, with its schema: one that the program did not list, or one of another form.
    table: ?[]const u8 = null,
    /// Why the pool had no connection for the request, when it waited for one until its deadline: the last connection that did
    /// not start, as the pool knows it when the program takes the event. Null when another one started after that, and when
    /// none has failed yet.
    connect: ?*const ConnectFailure = null,
    span: *const Span,
};

pub const SubmitError = error{
    /// Each slot for a request is in use.
    QueueFull,
    /// The parameters, or the text of a script, do not fit in `request_bytes`.
    RequestTooLarge,
    InvalidUtf8,
    /// PostgreSQL's type cannot hold the value of a parameter.
    TimestampOutOfRange,
    DateOutOfRange,
    TimeOutOfRange,
    NumericOutOfRange,
    InetPrefixTooLong,
    VectorTooLong,
    /// The SQL holds a zero byte.
    ZeroByteInText,
    /// The SQL starts or ends a transaction. The pool has calls for that.
    TransactionControl,
    TooManyParameters,
    /// The SQL of a COPY does not start with that word.
    NotCopy,
    /// The program has ended the transaction before.
    TransactionEnded,
    /// The transaction has another one inside that the program has not ended.
    NestedTransactionOpen,
    /// The transaction is inside eight others, which is the limit.
    NestedTooDeep,
    /// The request has `after`, and the pool knows no primary that has each change: `Config.require` is `any`.
    PositionNeedsPrimary,
    /// The pool is closed.
    Closed,
};

pub const CommitError = error{
    /// The program has ended the transaction before.
    TransactionEnded,
    /// The transaction has another one inside that the program has not ended. Both go on.
    NestedTransactionOpen,
};

pub const ListenError = error{
    /// Each slot for a request is in use. A channel has one for as long as the program listens to it.
    QueueFull,
    /// The name is empty, longer than 63 bytes, not UTF-8, or it holds a zero byte.
    InvalidChannel,
    /// Another request listens to the channel, or has not had its final event.
    AlreadyListening,
    /// The pool is closed.
    Closed,
};

pub const ReplicateError = error{
    /// Each slot for a request is in use. A replication has one for as long as it goes on.
    QueueFull,
    /// PostgreSQL's names of slots have from 1 to 63 bytes, each of them a small letter, a digit or `_`.
    InvalidSlot,
    /// The name is empty, longer than 63 bytes, not UTF-8, or it holds a zero byte.
    InvalidPublication,
    /// The pool has a replication or the snapshot of a new slot, or the program has not taken the final event of the last one.
    AlreadyReplicating,
    /// The pool is closed.
    Closed,
};

const testing = @import("std").testing;

test "each BEGIN fits in its limit" {
    const limits = @import("limits.zig");
    var buffer: [limits.begin_bytes_max]u8 = undefined;
    var writer: core.Writer = .init(&buffer);
    try (BeginOptions{ .deadline_ns = 0 }).write(&writer);
    try testing.expectEqualStrings("BEGIN", writer.written());
    writer.index = 0;
    try (BeginOptions{ .deadline_ns = 0, .server = .replica }).write(&writer);
    try testing.expectEqualStrings("BEGIN READ ONLY", writer.written());
    writer.index = 0;
    try (BeginOptions{ .deadline_ns = 0, .isolation = .repeatable_read, .is_read_only = true, .is_deferrable = true }).write(&writer);
    try testing.expectEqualStrings("BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY DEFERRABLE", writer.written());
}
