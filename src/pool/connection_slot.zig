//! One connection of the pool: its stream, its session and what it runs (docs/design.md §6 and §9). It asks for
//! each operation with a value, and it learns of each end. It is used again once every operation has ended.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const core = @import("core");
const scram = @import("scram");
const tls = @import("tls");
const config = @import("config.zig");
const event = @import("event.zig");
const limits = @import("limits.zig");
const request_slot = @import("request_slot.zig");
const Connection = connection.Connection;
const Index = request_slot.Index;
const Rows = @import("rows.zig").Rows;
const never = request_slot.never;

/// Names an operation until it ends.
pub const OperationId = packed struct(u16) {
    connection: u8,
    kind: enum(u8) { resolve, connect, receive, send, close },
};

pub const Operation = struct {
    id: OperationId,
    kind: union(enum) {
        /// Asks for the addresses of a DNS name.
        resolve: []const u8,
        connect: struct { address: config.Address, port: u16 },
        /// The same, to a server on this machine. It ends as an operation of the kind `connect`.
        connect_unix: config.UnixSocket,
        receive: []u8,
        send: []const u8,
        /// Ends each other operation of the connection, and closes its socket when it has one. The others say
        /// how they ended before this one does.
        close,
    },
};

/// How an operation ended.
pub const Result = union(enum) {
    /// The addresses of the name. No address is a failure.
    resolved: []const config.Address,
    connected,
    /// Zero says that the server ended the stream.
    received: usize,
    sent: usize,
    closed,
    failed,
};

/// What a connection is for. The first two take the requests for a server of that kind.
pub const Role = enum {
    primary,
    replica,
    /// It has the changes of `Pool.replicate`, and no request.
    replication,
};

/// Why a connection could not start.
pub const ConnectCause = enum {
    /// The name has no address.
    resolve,
    /// No address took the connection.
    connect,
    /// The server did not start a session in time.
    timeout,
    /// The server takes no TLS.
    tls_refused,
    /// The TLS session failed. The alert says why.
    tls,
    /// The server refused the login, or did not prove itself.
    authentication,
    /// The server speaks only an older version of the protocol.
    version,
    protocol,
    /// The server sent an error.
    server,
    /// The server ended the stream.
    ended,
    /// The server is a standby, or its sessions only read.
    not_primary,
    /// The connection is for a replica, and the server is no standby.
    not_replica,
    /// The connection is for a replication that cannot go on. The final event of the replication says why.
    replication,
    /// `Config.session_sql` failed. The error of the server says why.
    session_sql,
};

/// An event that waits for the program. `order` is its place among all events of the pool.
pub const Stash = struct { event: event.Event, request: Index, is_final: bool, order: u64 };

/// A request that did what it was for, and that waits for the server's position.
pub const Held = struct { request: Index, outcome: core.Outcome, rows_affected: u64 };

pub const ConnectionSlot = struct {
    /// One that carries a cancel goes where the canceled one is, and its role says nothing.
    role: Role = .primary,
    phase: enum { closed, resolving, connecting, open, closing } = .closed,
    connection: Connection = undefined,
    session: tls.Session = undefined,
    exchange: scram.Exchange = undefined,
    input: []u8,
    output: []u8,
    /// The memory of a handshake, by its place in the pool.
    handshake: ?u8 = null,
    /// The certificate that the handshake shows, by its place in the pool.
    identity: ?u8 = null,

    // The stream.
    has_socket: bool = false,
    opening_in_flight: bool = false,
    receive_in_flight: bool = false,
    send_in_flight: bool = false,
    close_in_flight: bool = false,
    /// The socket takes nothing more. What the server sent before can still arrive.
    is_send_broken: bool = false,
    /// Whether the next address gets a try after the close.
    tries_next_address: bool = false,
    endpoint: u8 = 0,
    addresses: [limits.addresses_max]config.Address = undefined,
    address_count: u8 = 0,
    address: u8 = 0,
    /// The round of `Reconnect`, or of the endpoint in `ReplicaChoice`, in which it started.
    round: u32 = 0,
    /// The one of `Credential` in which it logged in.
    credential_generation: u32 = 0,

    started_ns: u64 = 0,

    // The session.
    /// Whether `connection` has events to give.
    has_session: bool = false,
    is_ready: bool = false,
    /// It takes no more work, and closes when it has none.
    is_retired: bool = false,
    /// Whether it closes because a probe got no answer.
    is_probe_lost: bool = false,
    /// The end of the phase, of a probe, or of a rollback of the pool.
    limit_ns: u64 = never,
    idle_since_ns: u64 = 0,
    retire_at_ns: u64 = never,

    // The work.
    /// The requests that the connection runs, and how many of them have ended.
    running: [connection.limits.batch_statements_max]Index = undefined,
    running_count: u8 = 0,
    ended_count: u8 = 0,
    /// Whether each of them is one statement of `bundle`. If not, one request has each part.
    is_bundle: bool = false,
    bundle: connection.Request = undefined,
    bundle_parts: [connection.limits.batch_statements_max]connection.Part = undefined,
    transaction: ?Index = null,
    /// The transaction whose statements run: `transaction`, or one inside it. `level_depth` is how many were around it when
    /// they went out.
    level: Index = undefined,
    level_depth: u8 = 0,
    /// Whether the connection has the COMMIT or the ROLLBACK of its transaction.
    is_end_sent: bool = false,
    needs_rollback: bool = false,
    /// A request that is no program's.
    own: enum {
        none,
        probe,
        rollback,
        /// A LISTEN or an UNLISTEN. The first of `running` is the request that it is for.
        command,
        /// The changes of a replication, for as long as the connection has a session.
        replication,
        /// `Config.session_sql`, which lies in `bundle`. The connection is not ready until it ends.
        session_sql,
    } = .none,
    stash: ?Stash = null,
    rows: Rows = undefined,
    copy_reader: connection.CopyReader = undefined,
    notification: connection.Notification = undefined,
    /// The request whose rows wait for `more`.
    paused_by: ?Index = null,
    /// Whether the program called `more` before it let go of the rows.
    wants_more: bool = false,

    // The position.
    /// The place in the log that the server told last, in answer to a request of the pool. Null: it did not say it.
    position: ?core.Position = null,
    /// Whether the server did not show that it has what the running request must see. The program learns nothing of it.
    is_behind: bool = false,
    held: ?Held = null,

    // The cancel.
    /// When the connection closes, because a request that was stopped has not ended.
    stop_at_ns: u64 = never,
    cancel: union(enum) { none, wanted, carried_by: u8 } = .none,
    /// Whether this connection only carries a cancel.
    is_canceler: bool = false,
    /// The connection whose request this one cancels. Null once that one is gone.
    cancels: ?u8 = null,
    /// Whether the server took the cancel, or never got it. If not, it can still act.
    is_cancel_over: bool = true,
    /// Whether the stream ended with an error, and not with the server's end.
    has_failed: bool = false,

    pub fn init(input: []u8, output: []u8) ConnectionSlot {
        return .{ .input = input, .output = output };
    }

    /// Whether the slot can start a new connection.
    pub fn is_free(self: *const ConnectionSlot) bool {
        return self.phase == .closed and !self.has_session and self.stash == null and self.cancel == .none;
    }

    /// Whether nothing runs on the connection, and nothing can still hit what runs next. So it can take a request from
    /// the queue.
    pub fn is_available(self: *const ConnectionSlot) bool {
        return self.can_work() and self.is_unused();
    }

    /// Whether nothing runs on the connection.
    pub fn is_unused(self: *const ConnectionSlot) bool {
        return self.transaction == null and self.own == .none and self.running_count == 0 and self.connection.is_idle();
    }

    /// Whether the connection can take one more request of its own transaction. A cancel that is on its way could
    /// hit it.
    pub fn can_work(self: *const ConnectionSlot) bool {
        return self.phase == .open and self.is_ready and self.connection.phase == .ready and self.cancel == .none and self.stop_at_ns == never;
    }

    /// Whether it has a session and no part in a cancel. So it cannot start, and it has no keys to derive.
    pub fn is_steady(self: *const ConnectionSlot) bool {
        return self.phase == .open and self.connection.phase == .ready and self.cancel == .none and self.cancels == null and !self.is_canceler;
    }

    /// The first time at which something of it ends that lasts too long.
    pub fn first_end_ns(self: *const ConnectionSlot) u64 {
        return @min(self.limit_ns, self.stop_at_ns);
    }

    /// Whether its login has keys to derive.
    pub fn is_deriving(self: *const ConnectionSlot) bool {
        return self.has_session and self.connection.is_deriving();
    }

    /// Whether it wants a cancel, or carries one.
    pub fn is_in_cancel(self: *const ConnectionSlot) bool {
        return self.cancel == .wanted or self.cancels != null or (self.is_canceler and !self.is_free());
    }

    pub fn is_starting(self: *const ConnectionSlot) bool {
        return self.phase != .closed and !self.is_ready;
    }

    /// Makes the slot ready for its next connection.
    pub fn reset(self: *ConnectionSlot) void {
        assert(self.is_free() and self.handshake == null and self.identity == null and self.running_count == 0 and self.transaction == null and self.held == null);
        const role = self.role;
        self.* = .init(self.input, self.output);
        self.role = role;
    }

    /// Whether a replica answers here. A server that became the primary is none.
    pub fn has_replica(self: *const ConnectionSlot) bool {
        return self.phase == .open and self.is_ready and self.role == .replica and self.connection.settings.is_standby;
    }

    pub fn current_address(self: *const ConnectionSlot) config.Address {
        assert(self.address < self.address_count);
        return self.addresses[self.address];
    }

    /// Ends the session and then its stream.
    pub fn close(self: *ConnectionSlot, cause: connection.CloseCause, now_ns: u64) void {
        assert(self.phase == .open and self.has_session);
        self.connection.close(cause);
        self.start_closing(now_ns);
    }

    /// Ends the stream after the last words of the session.
    pub fn start_closing(self: *ConnectionSlot, now_ns: u64) void {
        if (self.phase == .closing or self.phase == .closed) return;
        self.phase = .closing;
        self.limit_ns = now_ns +| limits.terminate_ns_max;
        self.finish_closing();
    }

    /// Whether it runs the way back to a savepoint. A cancel must not hit that one, because the outer transaction would end
    /// with it.
    pub fn runs_way_back(self: *const ConnectionSlot) bool {
        const oldest = self.connection.oldest() orelse return false;
        return oldest.kind == .rollback_to;
    }

    /// What comes next has `wait_ns` to come. One that closes keeps the time of its last words.
    pub fn start_wait(self: *ConnectionSlot, now_ns: u64, wait_ns: u64) void {
        if (self.phase == .open) self.limit_ns = now_ns +| wait_ns;
    }

    /// What the connection waited for is over. One that closes keeps the time of its last words.
    pub fn end_wait(self: *ConnectionSlot) void {
        if (self.phase == .open) self.limit_ns = never;
    }

    /// The program gave its data for now. When it gave none, it says with `more` that it has some.
    pub fn release_copy_writer(self: *ConnectionSlot, waits: bool) void {
        const writer = &self.connection.copy_writer.internal;
        if (!writer.is_given()) return;
        self.connection.take_writer_back(waits or (writer.is_empty() and !self.wants_more));
    }

    fn has_operation(self: *const ConnectionSlot) bool {
        return self.opening_in_flight or self.receive_in_flight or self.send_in_flight or self.close_in_flight;
    }

    /// The slot is closed once nothing of its stream is left.
    pub fn finish_closing(self: *ConnectionSlot) void {
        assert(self.phase == .closing);
        if (self.has_socket or self.has_operation()) return;
        self.phase = if (self.tries_next_address) .connecting else .closed;
        self.tries_next_address = false;
        self.limit_ns = never;
    }

    /// The next operation of a slot that has no session, or that ends one. Null when it needs none. The caller starts it.
    pub fn next_operation(self: *ConnectionSlot, index: u8, endpoint: *const config.Endpoint, now_ns: u64, connect_ns: u64) ?Operation {
        switch (self.phase) {
            // Its operations come from `next_send` and `next_receive`.
            .open => unreachable,
            .closed => return null,
            .resolving => {
                if (!self.start_opening(now_ns, connect_ns)) return null;
                return .{ .id = .{ .connection = index, .kind = .resolve }, .kind = .{ .resolve = endpoint.host.name } };
            },
            .connecting => {
                if (!self.start_opening(now_ns, connect_ns)) return null;
                return .{ .id = .{ .connection = index, .kind = .connect }, .kind = switch (endpoint.host) {
                    .name, .address => .{ .connect = .{ .address = self.current_address(), .port = endpoint.port } },
                    .socket_directory => |directory| .{ .connect_unix = .{ .directory = directory, .port = endpoint.port } },
                } };
            },
            .closing => return self.next_closing_operation(index, now_ns),
        }
    }

    /// The last words of the session, and then the close.
    fn next_closing_operation(self: *ConnectionSlot, index: u8, now_ns: u64) ?Operation {
        if (self.close_in_flight) return null;
        if (now_ns < self.limit_ns and self.has_socket) {
            if (self.next_send()) |bytes| return .{ .id = .{ .connection = index, .kind = .send }, .kind = .{ .send = bytes } };
            if (self.is_sending_last_bytes()) return null;
        }
        self.close_in_flight = true;
        self.limit_ns = never;
        return .{ .id = .{ .connection = index, .kind = .close }, .kind = .close };
    }

    fn start_opening(self: *ConnectionSlot, now_ns: u64, connect_ns: u64) bool {
        if (self.opening_in_flight) return false;
        self.opening_in_flight = true;
        self.limit_ns = now_ns +| connect_ns;
        return true;
    }

    /// Whether the last words are on their way. A send of a request that did not go out waits for nothing.
    fn is_sending_last_bytes(self: *ConnectionSlot) bool {
        return self.send_in_flight and self.connection.send_buffer().len > 0;
    }

    /// The bytes that go to the socket now, or null. The caller sends them.
    pub fn next_send(self: *ConnectionSlot) ?[]const u8 {
        if (self.send_in_flight or self.is_send_broken) return null;
        const bytes = self.connection.send_buffer();
        if (bytes.len == 0) return null;
        self.send_in_flight = true;
        return bytes;
    }

    /// Where the next bytes of the socket go, or null. The caller starts a receive.
    pub fn next_receive(self: *ConnectionSlot) ?[]u8 {
        if (self.receive_in_flight) return null;
        // The connection gives no memory while the program can have rows of it. This also moves what is in the input,
        // so it comes only when no receive writes there.
        const buffer = self.connection.receive_buffer();
        if (buffer.len == 0) return null;
        self.receive_in_flight = true;
        return buffer;
    }

    /// Whether the socket has all that the connection wrote, and nothing follows from that.
    pub fn is_sent(self: *const ConnectionSlot) bool {
        return self.phase == .open and !self.is_send_broken and self.connection.is_sent();
    }

    /// The end of a receive. Zero bytes are the end of the stream, and null is a failure.
    pub fn complete_receive(self: *ConnectionSlot, count: ?usize) void {
        assert(self.receive_in_flight);
        self.receive_in_flight = false;
        if (count == null) self.has_failed = true;
        const bytes = count orelse 0;
        if (bytes > 0) self.connection.received(bytes) else self.connection.end_of_stream();
        if (self.phase == .closing) self.finish_closing();
    }

    /// The end of a send. Null is a failure.
    pub fn complete_send(self: *ConnectionSlot, count: ?usize) void {
        assert(self.send_in_flight);
        self.send_in_flight = false;
        if (count) |bytes| self.connection.sent(bytes) else self.is_send_broken = true;
        if (self.phase == .closing) self.finish_closing();
    }

    pub fn complete_close(self: *ConnectionSlot) void {
        assert(self.close_in_flight);
        assert(!self.opening_in_flight and !self.receive_in_flight and !self.send_in_flight);
        self.close_in_flight = false;
        self.has_socket = false;
        if (self.phase == .closing) self.finish_closing();
    }
};
