//! connection: one session with a PostgreSQL server, as a state machine over two buffers that the caller
//! owns (docs/design.md §6). It has no socket and no clock. The caller moves the bytes, and `next` gives
//! what happened.
//!
//! - `connection.zig` holds the buffers and the queue of requests.
//! - `connection_receive.zig` takes the server's messages.
//! - `progress.zig` holds the rules of one request, and `write_cursor.zig` writes its messages.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const value = @import("value");
const wire = @import("wire");
const receive = @import("connection_receive.zig");
const request_module = @import("request.zig");
const server_error = @import("server_error.zig");
const session_start = @import("session_start.zig");
const write_cursor = @import("write_cursor.zig");
const Progress = progress.Progress;
const WriteCursor = write_cursor.WriteCursor;

pub const limits = @import("limits.zig");
pub const progress = @import("progress.zig");
pub const Parameters = request_module.Parameters;
pub const Part = request_module.Part;
pub const Request = request_module.Request;
pub const Rows = @import("rows.zig").Rows;
pub const ServerError = server_error.ServerError;
pub const Login = session_start.Login;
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
            .ended, .authentication, .version, .unusable => .connection,
        };
    }
};

/// What happened. Each slice in it is valid until the next call of `next`.
pub const Event = union(enum) {
    /// The session has started, and takes requests.
    started,
    /// Rows of the oldest request.
    rows: Rows,
    /// The oldest request has ended. It gets this event once, and no other event after it.
    ended: Ended,
    /// The connection takes and gives nothing more. It comes once, after the end of each request.
    closed: Closed,
};

pub const Ended = struct {
    request: *const Request,
    /// Null when the request did what it was for.
    cause: ?core.Cause,
    outcome: core.Outcome,
    rows: u64,
    server: ?ServerError,
    /// The last warning that the server sent while the request ran.
    warning: ?ServerError,
};

pub const Closed = struct { cause: CloseCause, server: ?ServerError };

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
    /// The longest message that is kept whole is as long as `input`.
    input: []u8,
    /// It holds the startup message, each message of a login, and the longest statement with its parameters and
    /// `limits.statement_overhead_bytes_max`.
    output: []u8,
    statements: []const value.Description,
};

pub const Connection = struct {
    statements: []const value.Description,
    phase: enum { starting, ready, closing, closed } = .starting,
    close_cause: CloseCause = .ended,

    input: []u8,
    input_start: usize = 0,
    input_end: usize = 0,
    is_stream_ended: bool = false,
    /// The bytes of the rows that the last event holds.
    rows_bytes: usize = 0,
    /// The bytes of a row that is too long, which have not arrived or are not dropped.
    long_row_left: usize = 0,

    output: []u8,
    output_start: usize = 0,
    output_end: usize = 0,
    /// The bytes of the stream before `output[0]`.
    output_before: u64 = 0,
    /// The bytes of the stream that `send_buffer` has given.
    given: u64 = 0,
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

    pub fn init(options: *const Options) Connection {
        assert(options.input.len > wire.constants.header_bytes);
        assert(options.input.len <= wire.limits.message_length_max);
        assert(options.output.len <= wire.limits.message_length_max);
        assert(options.statements.len <= limits.statements_max);
        return .{ .input = options.input, .output = options.output, .statements = options.statements };
    }

    /// Writes the startup message. The caller has a stream of bytes to the server.
    pub fn open(self: *Connection, options: *const StartOptions) core.Writer.StringError!void {
        assert(self.phase == .starting and self.output_end == 0);
        var writer: core.Writer = .init(self.output);
        try self.start.write(&writer, options);
        self.output_end = writer.index;
    }

    /// Sends a request after those that the connection has. The caller sends a second one only in the
    /// transaction of the first.
    pub fn submit(self: *Connection, request: *const Request) void {
        assert(self.phase == .ready);
        assert(self.queue_count < self.queue.len);
        if (self.queue_count > 0) assert(self.takes_behind(request));
        request.check();
        self.queue[self.queue_count] = self.plan(request);
        self.queue_count += 1;
        self.fill();
    }

    /// Whether the request belongs to the transaction that the last one leaves open.
    fn takes_behind(self: *const Connection, request: *const Request) bool {
        const last = self.queue[self.queue_count - 1].request;
        return last.is_in_transaction and last.kind == .statements and request.is_in_transaction and request.begin == null;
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

    /// The bytes that wait for the socket. The caller sends them, and calls `sent`.
    pub fn send_buffer(self: *Connection) []const u8 {
        self.given = self.output_before + self.output_end;
        return self.output[self.output_start..self.output_end];
    }

    pub fn sent(self: *Connection, count: usize) void {
        assert(count <= self.output_end - self.output_start);
        assert(self.output_before + self.output_start + count <= self.given);
        self.output_start += count;
        if (self.output_start < self.output_end) return;
        self.output_before += self.output_end;
        self.output_start = 0;
        self.output_end = 0;
        self.fill();
    }

    /// The room for the next bytes of the socket. It is empty while the last event holds rows, because the
    /// rows lie in the same buffer.
    pub fn receive_buffer(self: *Connection) []u8 {
        if (self.rows_bytes > 0) return self.input[0..0];
        const left = self.unread();
        std.mem.copyForwards(u8, self.input[0..left.len], left);
        self.input_start = 0;
        self.input_end = left.len;
        return self.input[self.input_end..];
    }

    pub fn received(self: *Connection, count: usize) void {
        assert(count <= self.input.len - self.input_end);
        assert(!self.is_stream_ended);
        self.input_end += count;
    }

    /// The stream ended or failed. The messages that arrived before still count.
    pub fn end_of_stream(self: *Connection) void {
        self.is_stream_ended = true;
    }

    /// Ends the connection. `next` then gives the end of each request.
    pub fn close(self: *Connection, cause: CloseCause) void {
        if (self.phase == .closing or self.phase == .closed) return;
        self.phase = .closing;
        self.close_cause = cause;
        self.start.forget_login();
    }

    /// The next event, or null when the connection waits for the socket or for a request.
    pub fn next(self: *Connection) ?Event {
        self.input_start += self.rows_bytes;
        self.rows_bytes = 0;
        if (self.phase == .starting or self.phase == .ready) {
            if (receive.next(self)) |event| return event;
        }
        return switch (self.phase) {
            .starting, .ready, .closed => null,
            .closing => self.next_end(),
        };
    }

    pub fn unread(self: *const Connection) []const u8 {
        assert(self.input_start <= self.input_end);
        return self.input[self.input_start..self.input_end];
    }

    /// Takes the oldest request from the queue, whose progress has come to `end`.
    pub fn pop(self: *Connection, end: *const progress.End) Ended {
        assert(self.queue_count > 0);
        const ended: Ended = .{
            .request = self.queue[0].request,
            .cause = end.cause,
            .outcome = end.outcome,
            .rows = end.rows,
            .server = if (self.has_error_of_oldest()) self.server_error.view() else null,
            .warning = if (self.has_warning) self.warning.view() else null,
        };
        self.has_warning = false;
        self.queue_count -= 1;
        self.written_count -|= 1;
        std.mem.copyForwards(Pending, self.queue[0..self.queue_count], self.queue[1..][0..self.queue_count]);
        return ended;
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
        return end_at <= self.given;
    }

    /// The commit of a transaction is its last request.
    fn is_commit_given(self: *const Connection) bool {
        const last = &self.queue[self.queue_count - 1];
        return last.request.kind == .commit and self.is_given(last);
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
                .part_count = @intCast(request.parts.len),
                .unprepared = unprepared,
                .dynamic = dynamic,
            }),
            .cursor = .init(request, unprepared),
        };
    }

    /// Writes what the output has room for. A request waits here while the one before it is described.
    pub fn fill(self: *Connection) void {
        var writer: core.Writer = .{ .buffer = self.output, .index = self.output_end };
        // What has no room waits for `sent`. An empty output has room for each statement and for a login.
        switch (self.phase) {
            .starting => self.start.write_due(&writer) catch assert(writer.index > 0),
            .ready => self.write_all(&writer) catch assert(writer.index > 0),
            .closing, .closed => return,
        }
        self.output_end = writer.index;
    }

    fn write_all(self: *Connection, writer: *core.Writer) core.Writer.Error!void {
        try self.write_copy_refusal(writer);
        for (self.written_count..self.queue_count) |index| {
            const pending = &self.queue[index];
            if (!pending.has_started) pending.* = self.plan(pending.request);
            pending.has_started = true;
            try pending.cursor.write(writer, pending.request, self.statements);
            if (!pending.cursor.is_whole()) return;
            pending.end_at = self.output_before + writer.index;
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
    _ = @import("progress.zig");
    _ = @import("progress_test.zig");
    _ = @import("server_error.zig");
    _ = @import("session_start.zig");
    _ = @import("write_cursor.zig");
}
