//! connection: one session with a PostgreSQL server, as a state machine over two buffers that the caller
//! owns (docs/design.md §6). It has no socket and no clock. The caller moves the bytes, and `next` gives
//! what happened.
//!
//! - `connection.zig` holds the queue of requests. `input.zig` and `output.zig` hold the buffers.
//! - `connection_send.zig` writes the requests, `connection_receive.zig` takes the server's messages, and
//!   `connection_tls.zig` starts and ends TLS. `connection_copy.zig` moves the data of a COPY from the client, and
//!   `connection_end.zig` ends the requests.
//! - `connection_replication.zig` serves a replication, which takes the place of the requests.
//! - `progress.zig` holds the rules of one request, and `write_cursor.zig` writes its messages.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const tls = @import("tls");
const value = @import("value");
const wire = @import("wire");
const connection_copy = @import("connection_copy.zig");
const connection_end = @import("connection_end.zig");
const connection_plain = @import("connection_plain.zig");
const connection_replication = @import("connection_replication.zig");
const connection_tls = @import("connection_tls.zig");
const receive = @import("connection_receive.zig");
const request_module = @import("request.zig");
const send = @import("connection_send.zig");
const server_error = @import("server_error.zig");
const session_start = @import("session_start.zig");
const write_cursor = @import("write_cursor.zig");
const Input = @import("input.zig").Input;
const Output = @import("output.zig").Output;
const Progress = progress.Progress;
const WriteCursor = write_cursor.WriteCursor;

pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");
pub const progress = @import("progress.zig");
pub const progress_copy = @import("progress_copy.zig");
pub const progress_plain = @import("progress_plain.zig");
pub const replication_place = @import("replication/replication_place.zig");
pub const Change = @import("change.zig").Change;
pub const ChangeError = @import("change.zig").ChangeError;
pub const Parameters = request_module.Parameters;
pub const Part = request_module.Part;
pub const Request = request_module.Request;
pub const CopyReader = @import("rows.zig").CopyReader;
pub const CopyWriter = @import("copy_writer.zig").CopyWriter;
pub const CopyWriterError = @import("copy_writer.zig").Error;
pub const Replication = @import("replication/replication.zig").Replication;
pub const Rows = @import("rows.zig").Rows;
pub const Notice = wire.report.Report;
pub const Notification = wire.session.Notification;
pub const Severity = wire.report.Severity;
pub const ServerError = server_error.ServerError;
pub const StoredError = server_error.StoredError;
pub const TableLink = @import("replication/replication_table.zig").TableLink;
pub const whole_characters = server_error.whole_characters;
pub const Login = session_start.Login;
pub const TokenDemand = session_start.TokenDemand;
pub const Security = session_start.Security;
pub const StartOptions = session_start.Options;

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
    fn is_of_client(self: CloseCause) bool {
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
    rows: Rows,
    /// The oldest request is a COPY from the client, and the program can give its data.
    copy_writable: *CopyWriter,
    /// The oldest request is a COPY to the client, and this is its data.
    copy_data: CopyReader,
    /// A NOTIFY on a channel that the session listens to. Only a connection that hears notifications has this event.
    notification: Notification,
    /// The server said something that is no error. Only a connection that hears notices has this event.
    notice: Notice,
    /// A statement of the oldest request ran, and its transaction goes on. Only a bundle has this event.
    part_ended: PartEnded,
    /// The server sends its changes from now on. Only a connection with a replication has this event and the next one.
    replicating,
    /// A change of a table, or the start or the end of a transaction.
    change: *const Change,
    /// The oldest request has ended. It gets this event once, and no other event after it.
    ended: Ended,
    /// The connection takes and gives nothing more. It comes once, after the end of each request.
    closed: Closed,
};

pub const PartEnded = struct { part: u8, cause: ?core.Cause, rows: u64, warning: ?*const ServerError };

pub const Ended = struct {
    request: *const Request,
    /// The part that the cause is about. A bundle has no other end for it, nor for those behind it.
    part: u8,
    /// Null when the request did what it was for.
    cause: ?core.Cause,
    outcome: core.Outcome,
    rows: u64,
    server: ?*const ServerError,
    /// The last warning that the server sent while the request ran.
    warning: ?*const ServerError,
};

pub const Closed = struct { cause: CloseCause, server: ?*const ServerError, tls: ?tls.Failure };

/// A request that the connection has and has not ended.
pub const Pending = struct {
    request: *const Request,
    progress: Progress,
    cursor: WriteCursor,
    has_started: bool = false,
    /// The place in the stream after the last byte of the request, once that byte is in the output.
    end_at: ?u64 = null,
};

pub const Options = struct {
    /// The longest message that is kept whole is as long as `input`. With TLS, it is
    /// `tls.limits.record_bytes_max` shorter.
    input: []u8,
    /// It holds the startup message, each message of a login, and the longest statement with its parameters and
    /// `limits.statement_overhead_bytes_max`. With TLS, it has `tls.sealed_bytes_max` of that, and
    /// `tls.limits.flight_bytes_max`.
    output: []u8,
    statements: []const value.Description,
    /// Whether notifications are for the program, and whether notices are. If not, they are dropped.
    hears_notifications: bool = false,
    hears_notices: bool = false,
    /// What the connection is for, when it takes no requests. The output then holds
    /// `limits.replication_command_bytes_max`, which is sealed with TLS.
    replication: ?*Replication = null,
};

pub const Connection = struct {
    statements: []const value.Description,
    hears_notifications: bool,
    hears_notices: bool,
    phase: enum { tls_requested, tls_handshake, starting, ready, closing, closed } = .starting,
    close_cause: CloseCause = .ended,

    input: Input,
    /// The bytes of the rows, the data or the notification that the last event holds.
    rows_bytes: usize = 0,
    /// The bytes of a row that is too long, which have not arrived or are not dropped.
    long_row_left: usize = 0,

    output: Output,
    /// What the server should still hear after the close.
    farewell: []const u8 = "",
    /// Null in cleartext.
    session: ?*tls.Session = null,
    tls_failure: ?tls.Failure = null,
    /// The answer to a COPY that the program did not ask for as one.
    copy_refusal: enum { none, alone, with_sync } = .none,
    copy_writer: CopyWriter = .{},
    replication: ?*Replication = null,
    /// The caller's clock, in microseconds since 2000-01-01. Only a replication tells it to the server.
    clock_us: i64 = 0,

    start: session_start.SessionStart = .{},
    settings: session_start.Settings = .{},
    key: session_start.StoredKey = .{},
    prepared: std.StaticBitSet(limits.statements_max) = .initEmpty(),

    /// The oldest request first. The server answers them in this order.
    queue: [limits.requests_max]Pending = undefined,
    queue_count: usize = 0,
    /// The requests that are whole in the output.
    written_count: usize = 0,

    column_type_ids: [value.limits.columns_max]u32 = undefined,
    column_count: usize = 0,
    server_error: server_error.StoredError = .{},
    /// Whether `server_error` holds the reason of the close.
    is_error_of_close: bool = false,
    /// Whether a request that is for a program ended because the connection closed.
    has_ended_by_close: bool = false,
    warning: server_error.StoredError = .{},
    has_warning: bool = false,
    /// Whether a statement of the transaction did not run, and the server does not know that it had to.
    is_spoiled: bool = false,
    /// Whether BEGIN failed. The server then runs what is behind it with no transaction.
    lacks_transaction: bool = false,
    /// Whether the first message can have reached the server.
    has_asked: bool = false,
    /// The last event that `next` gave.
    event: Event = .started,

    pub fn init(options: *const Options) Connection {
        assert(options.statements.len <= limits.statements_max);
        assert(options.replication == null or options.output.len >= limits.replication_command_bytes_max);
        return .{
            .input = .init(options.input),
            .output = .init(options.output),
            .statements = options.statements,
            .hears_notifications = options.hears_notifications,
            .hears_notices = options.hears_notices,
            .replication = options.replication,
        };
    }

    /// Starts the session. The caller has a stream of bytes to the server.
    pub fn open(self: *Connection, options: *const StartOptions) core.Writer.StringError!void {
        assert(self.phase == .starting and self.output.is_empty());
        self.start = .init(options);
        try self.begin(options.security);
    }

    /// Asks the server to cancel what another session runs. The caller then waits for the end of the stream,
    /// because the server gives no answer.
    pub fn open_cancel(self: *Connection, security: Security, key: *const wire.session.CancelKey) core.Writer.Error!void {
        assert(self.phase == .starting and self.output.is_empty());
        self.key.store(key);
        self.start = .{ .cancels = self.key.view() };
        self.begin(security) catch |err| switch (err) {
            error.NoSpaceLeft => return error.NoSpaceLeft,
            error.ZeroByteInText => unreachable,
        };
    }

    fn begin(self: *Connection, security: Security) core.Writer.StringError!void {
        var writer = self.output.writer() orelse return error.NoSpaceLeft;
        try self.start.write(&writer);
        switch (security) {
            .cleartext => self.output.keep(&writer),
            // The message goes out after the handshake. It was written here so that a wrong text fails now.
            .tls => |session| {
                self.start.is_startup_due = true;
                try connection_tls.begin(self, session, writer.written().len);
            },
        }
    }

    /// Sends a request after those that the connection has. The caller sends a second one only in the
    /// transaction of the first, or when one of the two reads the server's position.
    pub fn submit(self: *Connection, request: *const Request) void {
        assert(self.phase == .ready and self.replication == null);
        request.check();
        if (self.queue_count == 0 and connection_plain.submit(self, request)) return;
        self.submit_any(request);
    }

    pub noinline fn submit_any(self: *Connection, request: *const Request) void {
        assert(self.queue_count < self.queue.len);
        if (self.queue_count > 0) {
            assert(self.takes_behind(request));
        } else if (!request.is_in_transaction or request.begin != null) {
            self.is_spoiled = false;
            self.lacks_transaction = false;
        }
        send.add(self, request);
    }

    /// Whether the request belongs to the transaction that the last one leaves open, or one of them reads the position
    /// and no transaction is open between them.
    fn takes_behind(self: *const Connection, request: *const Request) bool {
        const last = self.queue[self.queue_count - 1].request;
        if (last.reads_position) return !request.is_in_transaction and !request.reads_position;
        if (request.reads_position) return !(last.is_in_transaction and last.kind == .statements);
        return last.is_in_transaction and last.kind == .statements and request.is_in_transaction and request.begin == null;
    }

    /// A statement of the open transaction did not run, and none of its others may commit without it. Those
    /// that are not written fail, and a commit rolls back.
    pub fn spoil(self: *Connection) void {
        self.is_spoiled = true;
    }

    /// Whether the login has work that waits for `derive`, and for nothing else.
    pub fn is_deriving(self: *const Connection) bool {
        return self.phase == .starting and self.start.stage == .deriving;
    }

    /// Runs one step of the keys of the login, about 0.25 ms. The caller serves its other connections between
    /// two steps.
    pub fn derive(self: *Connection) void {
        assert(self.is_deriving());
        self.start.derive();
        send.fill(self);
    }

    /// Sends the server what the program has stored, as soon as the socket has taken what is before it. When
    /// `asks_for_reply` is true, the server answers at once.
    pub fn send_status(self: *Connection, asks_for_reply: bool) void {
        const replication = self.replication.?;
        replication.tell(asks_for_reply);
        connection_replication.fill(self, replication);
    }

    /// Writes the places that the program confirmed since the last status, as one, when the socket has taken what is before
    /// them.
    pub fn send_confirmed(self: *Connection) void {
        connection_replication.fill(self, self.replication.?);
    }

    /// Whether the session has ended all its requests and can take one.
    pub fn is_idle(self: *const Connection) bool {
        return self.phase == .ready and self.queue_count == 0;
    }

    /// What a cancel of the oldest request must hold, or null when the server gave none.
    pub fn cancel_key(self: *const Connection) ?wire.session.CancelKey {
        return self.key.view();
    }

    /// The bytes that wait for the socket. The caller sends them, and calls `sent`. After the close, they say
    /// goodbye to the server: the caller can send them once more, and waits for no answer.
    pub fn send_buffer(self: *Connection) []const u8 {
        if (self.is_closing()) return self.farewell;
        if (self.phase == .starting and !self.start.is_startup_due) self.has_asked = true;
        return self.output.give() catch {
            self.close(.tls);
            return self.farewell;
        };
    }

    pub fn sent(self: *Connection, count: usize) void {
        if (self.is_closing()) {
            self.farewell = self.farewell[@min(count, self.farewell.len)..];
            return;
        }
        self.output.sent(count);
        if (self.output.is_empty()) send.fill(self);
    }

    /// The free space for the next bytes of the socket. It is empty while the last event holds rows, because the
    /// rows lie in the same buffer.
    pub fn receive_buffer(self: *Connection) []u8 {
        if (self.rows_bytes > 0) return self.input.buffer[0..0];
        return self.input.free_space();
    }

    pub fn received(self: *Connection, count: usize) void {
        // The bytes can come after the connection closed for another cause.
        if (self.is_closing()) return;
        self.input.received(count);
        if (self.replication) |replication| replication.is_heard = true;
    }

    /// The stream ended or failed. The messages that arrived before still count.
    pub fn end_of_stream(self: *Connection) void {
        self.input.is_ended = true;
    }

    /// Whether the server asked for the password or the token and has got it.
    pub fn has_shown_credential(self: *const Connection) bool {
        return self.start.has_shown_credential();
    }

    pub fn is_closing(self: *const Connection) bool {
        return self.phase == .closing or self.phase == .closed;
    }

    /// Ends the connection. `next` then gives the end of each request.
    pub fn close(self: *Connection, cause: CloseCause) void {
        if (self.is_closing()) return;
        const says_terminate = self.is_idle() and cause.is_of_client();
        self.phase = .closing;
        self.close_cause = cause;
        self.copy_writer.internal.end();
        self.start.forget_login();
        self.farewell = connection_tls.end(self, says_terminate);
    }

    /// Takes the writer back from the program, and sends what it wrote. When `waits` is true, the program gets the
    /// writer again only after `go_on`.
    pub fn take_writer_back(self: *Connection, waits: bool) void {
        connection_copy.take_writer_back(self, waits);
    }

    /// Stops the oldest request when it is a COPY from the client. The server then keeps nothing of it.
    pub fn refuse_data(self: *Connection) void {
        connection_copy.refuse(self);
    }

    /// Whether the socket has all that the connection wrote, and nothing follows from that. The program can write more into
    /// a COPY once the socket has the data before it, and a replication can have a place to tell.
    pub fn is_sent(self: *const Connection) bool {
        const can_have_more = self.copy_writer.internal.phase != .none or self.replication != null;
        return self.phase == .ready and self.output.is_empty() and !can_have_more;
    }

    /// Whether `next` has nothing to do. A pool asks each of its connections on each turn, and most of them wait for the
    /// server or for a request.
    pub fn is_quiet(self: *const Connection) bool {
        return self.phase == .ready and self.input.is_quiet() and self.copy_writer.internal.phase == .none and !connection_end.has_unwanted(self);
    }

    /// The next event, or null when the connection waits for the socket or for a request. The event is valid until
    /// the next call.
    pub fn next(self: *Connection) ?*const Event {
        if (self.is_quiet()) return null;
        if (self.rows_bytes > 0) self.drop_event();
        if (connection_plain.is_plain(self)) if (connection_plain.next(self)) |event| return event;
        return self.next_of_any();
    }

    /// The same for each request and each message. Its code is long, so it stays out of the way that most answers take.
    noinline fn next_of_any(self: *Connection) ?*const Event {
        if (self.copy_writer.internal.is_given()) self.take_writer_back(self.copy_writer.internal.is_empty());
        if (self.phase == .tls_requested) connection_tls.take_answer(self);
        if (self.phase == .tls_handshake) connection_tls.shake_hands(self);
        if (self.phase == .starting or self.phase == .ready) {
            if (connection_end.next_unwanted(self) orelse receive.next(self) orelse connection_copy.give_writer(self)) |event| return event;
        }
        return switch (self.phase) {
            .tls_requested, .tls_handshake, .starting, .ready, .closed => null,
            .closing => connection_end.next_end(self),
        };
    }

    /// Drops the messages that the last event holds. The rows that nobody took are checked here.
    fn drop_event(self: *Connection) void {
        const is_right = self.event != .rows or self.event.rows.finish();
        self.input.drop_messages(self.rows_bytes);
        self.rows_bytes = 0;
        if (!is_right) self.close(.protocol);
    }

    /// Keeps the event until the next call of `next`.
    pub fn give(self: *Connection, event: Event) *const Event {
        self.event = event;
        return &self.event;
    }

    /// The request that the next event is about, or null when there is none.
    pub fn oldest(self: *const Connection) ?*const Request {
        return if (self.queue_count > 0) self.queue[0].request else null;
    }
};

comptime {
    // This runs the comptime block of `value`, which the C of stdx needs.
    _ = value;
}

test {
    _ = @import("change.zig");
    _ = @import("connection_copy.zig");
    _ = @import("connection_end.zig");
    _ = @import("connection_plain.zig");
    _ = @import("connection_receive.zig");
    _ = @import("connection_send.zig");
    _ = @import("connection_tls.zig");
    _ = @import("input.zig");
    _ = @import("output.zig");
    _ = @import("progress.zig");
    _ = @import("progress_test.zig");
    _ = @import("replication/replication.zig");
    _ = @import("replication/replication_answer.zig");
    _ = @import("replication/replication_command.zig");
    _ = @import("replication/replication_place.zig");
    _ = @import("replication/replication_stream.zig");
    _ = @import("replication/replication_table.zig");
    _ = @import("server_error.zig");
    _ = @import("copy_writer.zig");
    _ = @import("rows.zig");
    _ = @import("session_start.zig");
    _ = @import("write_cursor.zig");
}
