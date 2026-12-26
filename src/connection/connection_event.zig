//! What a connection says that happened (docs/design.md §6).
const core = @import("core");
const tls = @import("tls");
const wire = @import("wire");
const copy_writer = @import("copy_writer.zig");
const request_module = @import("request.zig");
const NewSlot = @import("replication/replication_answer.zig").NewSlot;
const rows_module = @import("rows.zig");
const Change = @import("change.zig").Change;
const ServerError = @import("server_error.zig").ServerError;

/// Why a connection takes no more requests.
pub const CloseCause = enum {
    /// The server ended the stream, or the network failed.
    ended,
    /// The server sent a FATAL error.
    server,
    /// The server broke the protocol.
    protocol,
    authentication,
    version,
    encoding,
    /// The server does not take TLS.
    tls_refused,
    /// The TLS session failed. `Closed.tls` can say why.
    tls,
    /// A request left the session in a state that no other request can follow.
    unusable,
    deadline,
    /// The program closed the pool.
    closed,

    /// Why a request failed that did not fail before. The cause is that of the oldest request. The others
    /// lost their connection.
    pub fn of_request(self: CloseCause, is_oldest: bool) core.Cause {
        if (!is_oldest and self != .closed) return .connection;
        return switch (self) {
            .server => .server,
            .protocol, .encoding => .protocol,
            .deadline => .deadline,
            .closed => .closed,
            .ended, .authentication, .version, .tls_refused, .tls, .unusable => .connection,
        };
    }

    /// Whether the client ends a session that the server still holds for a good one.
    pub fn is_of_client(self: CloseCause) bool {
        return switch (self) {
            .encoding, .unusable, .deadline, .closed => true,
            .ended, .server, .protocol, .authentication, .version, .tls_refused, .tls => false,
        };
    }
};

/// What happened. Each slice in it is valid until the next call of `next`.
pub const Event = union(enum) {
    /// The session has started, and takes requests.
    started,
    /// Rows of the oldest request.
    rows: rows_module.Rows,
    /// The oldest request is a COPY from the client, and the program can give its data.
    copy_writable: *copy_writer.CopyWriter,
    /// The oldest request is a COPY to the client, and this is its data.
    copy_data: rows_module.CopyReader,
    /// A NOTIFY on a channel that the session listens to. Only a connection that receives notifications has this event.
    notification: wire.session.Notification,
    /// The server said something that is no error. Only a connection that receives notices has this event.
    notice: wire.report.Report,
    /// A statement of the oldest request ran, and its transaction goes on. Only a bundle has this event.
    part_ended: PartEnded,
    /// The server sends its changes from now on. Only a connection with a replication has this event and the next one.
    replicating,
    /// The server has made the slot, and it holds the snapshot for as long as the connection lives.
    slot_made: *const NewSlot,
    /// A change of a table, or the start or the end of a transaction.
    change: *const Change,
    /// The oldest request has ended. It gets this event once, and no other event after it.
    ended: Ended,
    /// The connection takes and gives nothing more. It comes once, after the end of each request.
    closed: Closed,
};

pub const PartEnded = struct { part: u8, cause: ?core.Cause, rows: u64, warning: ?*const ServerError };

pub const Ended = struct {
    request: *const request_module.Request,
    /// The part that the cause is about. A bundle has no other end for it, nor for those behind it.
    part: u8,
    /// How many of BEGIN and of the savepoints before the first statement did not run. The first of them is what failed.
    begins_left: u8,
    /// Null when the request did what it was for.
    cause: ?core.Cause,
    outcome: core.Outcome,
    rows: u64,
    server: ?*const ServerError,
    /// The last warning that the server sent while the request ran.
    warning: ?*const ServerError,
};

pub const Closed = struct { cause: CloseCause, server: ?*const ServerError, tls: ?tls.Failure };
