//! connection: one session with a PostgreSQL server, as a state machine over two buffers that the caller
//! owns (docs/design.md §6). It has no socket and no clock. The caller moves the bytes, and `next` gives
//! what happened.
//!
//! - `connection.zig` holds the queue of requests. `input.zig` and `output.zig` hold the buffers.
//! - `connection_receive.zig` takes the server's messages, and `connection_tls.zig` starts and ends TLS.
//! - `progress.zig` holds the rules of one request, and `write_cursor.zig` writes its messages.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const tls = @import("tls");
const value = @import("value");
const wire = @import("wire");
const connection_tls = @import("connection_tls.zig");
const receive = @import("connection_receive.zig");
const request_module = @import("request.zig");
const server_error = @import("server_error.zig");
const session_start = @import("session_start.zig");
const write_cursor = @import("write_cursor.zig");
const Input = @import("input.zig").Input;
const Output = @import("output.zig").Output;
const Progress = progress.Progress;
const WriteCursor = write_cursor.WriteCursor;

pub const limits = @import("limits.zig");
pub const progress = @import("progress.zig");
pub const Parameters = request_module.Parameters;
pub const Part = request_module.Part;
pub const Request = request_module.Request;
pub const Rows = @import("rows.zig").Rows;
pub const ServerError = server_error.ServerError;
pub const StoredError = server_error.StoredError;
pub const Login = session_start.Login;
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
    fn of_request(self: CloseCause, is_oldest: bool) core.Cause {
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
    /// A statement of the oldest request ran, and its transaction goes on. Only a bundle has this event.
    part_ended: PartEnded,
    /// The oldest request has ended. It gets this event once, and no other event after it.
    ended: Ended,
    /// The connection takes and gives nothing more. It comes once, after the end of each request.
    closed: Closed,
};

pub const PartEnded = struct { part: u8, cause: ?core.Cause, rows: u64, warning: ?ServerError };

pub const Ended = struct {
    request: *const Request,
    /// The part that the cause is about. A bundle has no other end for it, nor for those behind it.
    part: u8,
    /// Null when the request did what it was for.
    cause: ?core.Cause,
    outcome: core.Outcome,
    rows: u64,
    server: ?ServerError,
    /// The last warning that the server sent while the request ran.
    warning: ?ServerError,
};

pub const Closed = struct { cause: CloseCause, server: ?ServerError, tls: ?tls.Failure };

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
};

pub const Connection = struct {
    statements: []const value.Description,
    phase: enum { tls_requested, tls_handshake, starting, ready, closing, closed } = .starting,
    close_cause: CloseCause = .ended,

    input: Input,
    /// The bytes of the rows that the last event holds.
    rows_bytes: usize = 0,
    /// The bytes of a row that is too long, which have not arrived or are not dropped.
    long_row_left: usize = 0,

    output: Output,
    /// What the server should still hear after the close.
    farewell: []const u8 = "",
    /// Null in cleartext.
    session: ?*tls.Session = null,
    tls_failure: ?tls.Failure = null,
    copy_refusal: enum { none, alone, with_sync } = .none,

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
    /// Whether a request ended because the connection closed.
    has_ended_by_close: bool = false,
    warning: server_error.StoredError = .{},
    has_warning: bool = false,
    /// Whether a statement of the transaction did not run, and the server does not know that it had to.
    is_spoiled: bool = false,
    /// Whether BEGIN failed. The server then runs what is behind it with no transaction.
    lacks_transaction: bool = false,
    /// Whether the first message can have reached the server.
    has_asked: bool = false,

    pub fn init(options: *const Options) Connection {
        assert(options.statements.len <= limits.statements_max);
        return .{ .input = .init(options.input), .output = .init(options.output), .statements = options.statements };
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
    /// transaction of the first.
    pub fn submit(self: *Connection, request: *const Request) void {
        assert(self.phase == .ready);
        assert(self.queue_count < self.queue.len);
        if (self.queue_count > 0) assert(self.takes_behind(request));
        request.check();
        if (!request.is_in_transaction or request.begin != null) {
            self.is_spoiled = false;
            self.lacks_transaction = false;
        }
        self.queue[self.queue_count] = self.plan(request);
        self.queue_count += 1;
        self.fill();
    }

    /// Whether the request belongs to the transaction that the last one leaves open.
    fn takes_behind(self: *const Connection, request: *const Request) bool {
        const last = self.queue[self.queue_count - 1].request;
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
        self.fill();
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
        if (self.output.is_empty()) self.fill();
    }

    /// The room for the next bytes of the socket. It is empty while the last event holds rows, because the
    /// rows lie in the same buffer.
    pub fn receive_buffer(self: *Connection) []u8 {
        if (self.rows_bytes > 0) return self.input.buffer[0..0];
        return self.input.room();
    }

    pub fn received(self: *Connection, count: usize) void {
        // The bytes can come after the connection closed for another cause.
        if (!self.is_closing()) self.input.received(count);
    }

    /// The stream ended or failed. The messages that arrived before still count.
    pub fn end_of_stream(self: *Connection) void {
        self.input.is_ended = true;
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
        self.start.forget_login();
        self.farewell = connection_tls.end(self, says_terminate);
    }

    /// The next event, or null when the connection waits for the socket or for a request.
    pub fn next(self: *Connection) ?Event {
        // A pool asks each of its connections on each turn, and most of them have nothing.
        if (self.is_idle() and self.input.is_quiet()) return null;
        self.input.drop_messages(self.rows_bytes);
        self.rows_bytes = 0;
        if (self.phase == .tls_requested) connection_tls.take_answer(self);
        if (self.phase == .tls_handshake) connection_tls.shake_hands(self);
        if (self.phase == .starting or self.phase == .ready) {
            if (self.next_unwanted() orelse receive.next(self)) |event| return event;
        }
        return switch (self.phase) {
            .tls_requested, .tls_handshake, .starting, .ready, .closed => null,
            .closing => self.next_end(),
        };
    }

    /// Takes the oldest request from the queue, whose progress has come to `end`.
    pub fn pop(self: *Connection, end: *const progress.End) Ended {
        assert(self.queue_count > 0);
        const lacks_commit = self.is_void(&self.queue[0]);
        const ended: Ended = .{
            .request = self.queue[0].request,
            .part = end.part,
            .cause = if (lacks_commit) end.cause orelse .transaction_aborted else end.cause,
            .outcome = if (lacks_commit) .not_committed else end.outcome,
            .rows = end.rows,
            .server = if (self.has_error_of_oldest()) self.server_error.view() else null,
            .warning = self.take_warning(),
        };
        self.queue_count -= 1;
        self.written_count -|= 1;
        std.mem.copyForwards(Pending, self.queue[0..self.queue_count], self.queue[1..][0..self.queue_count]);
        return ended;
    }

    pub fn take_warning(self: *Connection) ?ServerError {
        defer self.has_warning = false;
        return if (self.has_warning) self.warning.view() else null;
    }

    /// Whether the request is a commit that commits nothing: it rolls back, or the server has no transaction.
    fn is_void(self: *const Connection, pending: *const Pending) bool {
        return pending.request.kind == .commit and (pending.cursor.rolls_back or self.lacks_transaction);
    }

    fn has_error_of_oldest(self: *const Connection) bool {
        const is_told = self.phase != .closing or self.has_ended_by_close;
        return self.queue[0].progress.has_error or (self.is_error_of_close and !is_told);
    }

    /// The end of the oldest request, or of the connection once no request is left.
    fn next_end(self: *Connection) Event {
        if (self.queue_count == 0) {
            self.phase = .closed;
            return .{ .closed = .{
                .cause = self.close_cause,
                .server = if (self.is_error_of_close) self.server_error.view() else null,
                .tls = self.tls_failure,
            } };
        }
        const end = self.queue[0].progress.end_at_loss(self.close_cause.of_request(!self.has_ended_by_close), .{
            .is_whole = self.is_given(&self.queue[0]),
            .is_commit_whole = self.is_commit_given(),
        });
        const ended = self.pop(&end);
        self.has_ended_by_close = true;
        return .{ .ended = ended };
    }

    fn is_given(self: *const Connection, pending: *const Pending) bool {
        const end_at = pending.end_at orelse return false;
        return end_at <= self.output.given;
    }

    /// Whether the server can have a commit that commits. It is the last request of its transaction.
    fn is_commit_given(self: *const Connection) bool {
        const last = &self.queue[self.queue_count - 1];
        return last.request.kind == .commit and self.is_given(last) and !self.is_void(last);
    }

    /// What the server must do for a request. A request that waits behind another one is planned again
    /// before it is written, because the other can prepare its statements.
    fn plan(self: *const Connection, request: *const Request) Pending {
        var unprepared: progress.Parts = .initEmpty();
        var dynamic: progress.Parts = .initEmpty();
        for (request.parts, 0..) |*part, index| switch (part.statement) {
            .declared => |statement| {
                assert(statement < self.statements.len);
                if (!self.prepared.isSet(statement)) unprepared.set(index);
            },
            .dynamic => dynamic.set(index),
        };
        return .{
            .request = request,
            .progress = .init(&.{
                .kind = request.kind,
                .is_in_transaction = request.is_in_transaction,
                .begins = request.begin != null,
                .is_bundle = request.is_bundle,
                .part_count = @intCast(request.parts.len),
                .unprepared = unprepared,
                .dynamic = dynamic,
            }),
            .cursor = .init(request, unprepared, self.is_spoiled and request.kind == .commit),
        };
    }

    /// Whether the request is a statement that must not run, because one before it did not.
    fn is_unwanted(self: *const Connection, pending: *const Pending) bool {
        return self.is_spoiled and !pending.has_started and pending.request.kind == .statements;
    }

    /// A statement behind a BEGIN that fails would run, and commit by itself.
    fn waits_for_begin(self: *const Connection, index: usize) bool {
        return index > 0 and self.queue[index].request.kind == .statements and self.queue[index - 1].request.begin != null;
    }

    /// The end of the oldest request when it must not run, or null.
    fn next_unwanted(self: *Connection) ?Event {
        if (self.queue_count == 0 or !self.is_unwanted(&self.queue[0])) return null;
        assert(self.written_count == 0);
        const ended = self.pop(&.{ .cause = .transaction_aborted, .outcome = .not_committed, .rows = 0, .is_session_usable = true });
        self.fill();
        return .{ .ended = ended };
    }

    /// Writes what the output has room for. A request waits here while the one before it is described.
    pub fn fill(self: *Connection) void {
        var writer = self.output.writer() orelse return;
        // What has no room waits for `sent`. An empty output has room for each statement and for a login.
        switch (self.phase) {
            .starting => self.start.write_due(&writer) catch assert(!self.output.is_empty()),
            .ready => self.write_all(&writer) catch assert(!self.output.is_empty() or self.output.place(&writer) > self.output.written),
            .tls_requested, .tls_handshake, .closing, .closed => return,
        }
        self.output.keep(&writer);
    }

    fn write_all(self: *Connection, writer: *core.Writer) core.Writer.Error!void {
        try self.write_copy_refusal(writer);
        for (self.written_count..self.queue_count) |index| {
            const pending = &self.queue[index];
            if (self.is_unwanted(pending) or self.waits_for_begin(index)) return;
            if (!pending.has_started) pending.* = self.plan(pending.request);
            pending.has_started = true;
            try pending.cursor.write(writer, pending.request, self.statements);
            if (!pending.cursor.is_whole()) return;
            pending.end_at = self.output.place(writer);
            self.written_count += 1;
        }
    }

    /// The server drops a Sync that arrives while it waits for the data of a COPY. So a statement whose Sync
    /// is out needs another one.
    fn write_copy_refusal(self: *Connection, writer: *core.Writer) core.Writer.Error!void {
        if (self.copy_refusal == .none) return;
        const start = writer.index;
        errdefer writer.index = start;
        wire.client.copy_fail(writer, "trompa does not run COPY") catch |err| switch (err) {
            error.NoSpaceLeft => return error.NoSpaceLeft,
            error.ZeroByteInText => unreachable,
        };
        if (self.copy_refusal == .with_sync) try wire.client.sync(writer);
        self.copy_refusal = .none;
    }
};

comptime {
    // This runs the comptime block of `value`, which the C of stdx needs.
    _ = value;
}

test {
    _ = @import("connection_receive.zig");
    _ = @import("connection_tls.zig");
    _ = @import("input.zig");
    _ = @import("output.zig");
    _ = @import("progress.zig");
    _ = @import("progress_test.zig");
    _ = @import("server_error.zig");
    _ = @import("session_start.zig");
    _ = @import("write_cursor.zig");
}
