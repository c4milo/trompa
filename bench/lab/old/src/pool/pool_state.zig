//! The pool, without the types of a program's statements (docs/design.md §9). `pool.zig` gives it its memory.
//!
//! - `pool_submit.zig` takes requests and transactions, and `pool_work.zig` gives them to the connections.
//! - `pool_connect.zig` starts and ends connections, and `pool_stop.zig` ends requests before their time.
//! - `pool_replica.zig` has what is for replicas alone, and `pool_position.zig` asks a server for its place in the log.
//! - `complete` notes what the socket did. `turn` and `take` do the work that follows.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const core = @import("core");
const scram = @import("scram");
const stdx = @import("stdx");
const tls = @import("tls");
const value = @import("value");
const config_module = @import("config.zig");
const connect = @import("pool_connect.zig");
const connection_slot = @import("connection_slot.zig");
const ConnectionSet = @import("connection_set.zig").ConnectionSet;
const Connections = @import("connections.zig").Connections;
const credential_module = @import("credential.zig");
const event_module = @import("event.zig");
const limits = @import("limits.zig");
const log_module = @import("log.zig");
const pool_log = @import("pool_log.zig");
const replica = @import("pool_replica.zig");
const request_slot = @import("request_slot.zig");
const stop = @import("pool_stop.zig");
const work = @import("pool_work.zig");
const Config = config_module.Config;
const ConnectionSlot = connection_slot.ConnectionSlot;
const Event = event_module.Event;
const Index = request_slot.Index;
const List = request_slot.List;
const Now = event_module.Now;
const Operation = connection_slot.Operation;
const Reconnect = @import("reconnect.zig").Reconnect;
const ReplicaChoice = @import("replica_choice.zig").ReplicaChoice;
const RequestSlot = request_slot.RequestSlot;
const ServerRole = event_module.ServerRole;
const never = request_slot.never;

/// The last connection that did not start.
pub const ConnectFailure = struct {
    /// The place of the endpoint in `Config.endpoints`.
    endpoint: u8,
    cause: connection_slot.ConnectCause,
    server: ?connection.ServerError,
    tls: ?tls.Failure,
};

/// The connections to replicas.
pub const ReplicaStatus = struct {
    /// Those that can take a request, that run one, and that start.
    idle: usize = 0,
    busy: usize = 0,
    starting: usize = 0,
    /// The last one that did not start. Null once another one has. It can be `not_replica`, for the endpoint of the primary.
    /// Its slices are valid until the next `turn` or `take`.
    last_failure: ?ConnectFailure = null,
};

pub const Status = struct {
    /// The connections to the primary that can take a request, that run one, and that start.
    idle: usize,
    busy: usize,
    starting: usize,
    replicas: ReplicaStatus = .{},
    /// Whether the connection that hears notifications has a session. While it has none, the program hears nothing.
    is_listener_ready: bool = false,
    /// The requests and the transactions that wait for a connection.
    queued: usize,
    /// The transactions that the program has not ended.
    transactions: usize,
    /// Whether the pool waits for `set_password` or `set_token`. No connection starts until then.
    wants_credential: bool = false,
    /// Which token the server wants, after it refused one: JSON with the issuer and the scope (RFC 7628 §3.2.2).
    /// It is as the server sent it, and cut at 512 bytes. It goes with the next `set_token`.
    token_demand: ?[]const u8 = null,
    /// The last connection to the primary that did not start. Null once another one has. Its slices are valid until the
    /// next `turn` or `take`.
    last_failure: ?ConnectFailure,
};

pub const Memory = struct {
    statements: []const value.Description,
    /// How many of the connections carry a cancel. They are the last ones.
    cancels: usize,
    /// The connection that hears notifications, which is the last of those before the cancels.
    listener: ?u8 = null,
    /// The connections to replicas, behind those to the primary.
    replica_count: usize = 0,
    /// One for each connection to the primary that can start at one time, then those for the replicas, and then one for
    /// each connection that carries a cancel.
    rooms: []tls.Room,
    replica_rooms: usize = 0,
    is_room_used: []bool,
    requests: []RequestSlot,
    log_entries: []log_module.LogEntry,
    credential: []u8,
};

/// The last connection of its kind that did not start.
const LastFailure = struct {
    found: ?struct { endpoint: u8, cause: connection_slot.ConnectCause, has_error: bool, tls: ?tls.Failure } = null,
    server_error: connection.StoredError = .{},

    fn view(self: *const LastFailure) ?ConnectFailure {
        const last = if (self.found) |*found| found else return null;
        return .{
            .endpoint = last.endpoint,
            .cause = last.cause,
            .server = if (last.has_error) self.server_error.view() else null,
            .tls = last.tls,
        };
    }
};

pub const State = struct {
    memory: Memory,
    connections: Connections,
    config: Config,
    crypto: stdx.crypto.Context,
    credential: credential_module.Credential,
    keys: scram.KeyCache = .{},
    reconnect: Reconnect,
    replicas: ReplicaChoice,
    now: Now = .{ .monotonic_ns = 0, .unix_seconds = 0 },
    is_closing: bool = false,

    /// The slots that no request uses, those that wait for a connection, and those that ended without one.
    unused: List = .{},
    queue: List = .{},
    /// Those that wait for a replica.
    replica_queue: List = .{},
    /// The requests that wait for their LISTEN or their UNLISTEN.
    commands: List = .{},
    ended: List = .{},
    /// No deadline of a request comes before this time.
    deadline_ns: u64 = never,
    /// What the last event holds until the next `take`.
    taken: union(enum) { nothing, connection: u8, request: Index } = .nothing,
    /// How many events the pool has made. The program gets them in that order.
    events_made: u64 = 0,

    last_failures: std.EnumArray(ServerRole, LastFailure) = .initFill(.{}),
    log: log_module.Log,

    /// Starts where it lies, and does not move after this. The first `turn` starts the connections. `slots` has the
    /// connections that run requests, and then those that carry a cancel.
    pub fn init(self: *State, memory: *const Memory, slots: []ConnectionSlot, config: *const Config, crypto: stdx.crypto.Context) config_module.InitError!void {
        try config.check();
        try config.check_replicas(memory.replica_count);
        self.* = .{
            .memory = memory.*,
            .connections = .init(slots),
            .config = config.*,
            .crypto = crypto,
            .log = .{ .entries = memory.log_entries },
            .credential = .init(memory.credential, &config.auth),
            .reconnect = .{ .endpoint_count = @intCast(config.endpoints.len), .wait_ns_min = config.backoff_ns_min, .wait_ns_max = config.backoff_ns_max },
            .replicas = .{ .endpoint_count = @intCast(config.endpoints.len), .wait_ns_min = config.backoff_ns_min, .wait_ns_max = config.backoff_ns_max },
        };
        @memset(memory.is_room_used, false);
        // They lie before the connection that listens.
        const replicas_end = memory.listener orelse self.sessions().len;
        for (slots[replicas_end - memory.replica_count .. replicas_end]) |*slot| slot.role = .replica;
        for (memory.requests, 0..) |_, index| self.unused.push(memory.requests, @intCast(index));
        try connect.check_start(self);
    }

    pub fn set_password(self: *State, password: []const u8) credential_module.PasswordError!void {
        if (self.config.auth != .scram) return error.LoginTakesNoPassword;
        try scram.check_password(password);
        self.keep_credential(password, null);
    }

    pub fn set_token(self: *State, token: []const u8, bytes_max: usize, valid_until_ns: ?u64) credential_module.TokenError!void {
        const form = switch (self.config.auth) {
            .trust, .scram => return error.LoginTakesNoToken,
            .token => |*auth| auth.form,
        };
        try credential_module.check_token(form, token, bytes_max);
        self.keep_credential(token, valid_until_ns);
    }

    /// The logins that start from now on show this.
    fn keep_credential(self: *State, text: []const u8, valid_until_ns: ?u64) void {
        // A pool that closes logs in no more.
        if (self.is_closing) return;
        self.keys.wipe();
        self.credential.keep(text, valid_until_ns orelse never);
    }

    pub fn see(self: *State, now_ns: u64) void {
        self.now.monotonic_ns = @max(self.now.monotonic_ns, now_ns);
    }

    /// The connections that run requests. Those to the primary come first, then those to replicas, and then the one that
    /// hears notifications.
    pub fn sessions(self: *const State) []const ConnectionSlot {
        const slots = self.connections.all();
        return slots[0 .. slots.len - self.memory.cancels];
    }

    pub fn has_free_session(self: *const State) bool {
        const index = self.connections.free.first() orelse return false;
        return index < self.sessions().len;
    }

    /// The connections for which a request waits.
    pub fn with_requests(self: *const State) ConnectionSet {
        const replicas_end = self.memory.listener orelse self.sessions().len;
        const replicas_start = replicas_end - self.memory.replica_count;
        var found: ConnectionSet = .{};
        if (!self.queue.is_empty()) found = .range(0, replicas_start);
        if (!self.replica_queue.is_empty()) found = found.with(.range(replicas_start, replicas_end));
        if (!self.commands.is_empty()) found.add(self.memory.listener.?);
        return found;
    }

    /// The requests that wait for a server of this kind.
    pub fn queue_of(self: *State, role: ServerRole) *List {
        return switch (role) {
            .primary => &self.queue,
            .replica => &self.replica_queue,
        };
    }

    /// Does what is due, and writes the operations that the pool needs. The caller starts each of them.
    pub fn turn(self: *State, now: Now, operations: []Operation) usize {
        self.see(now.monotonic_ns);
        self.now.unix_seconds = now.unix_seconds;
        stop.expire(self);
        work.advance_unread(self);
        self.connections.note_changed();
        self.derive();
        connect.run_cancels(self);
        replica.use_primary(self);
        work.dispatch(self);
        connect.start_connections(self);
        replica.start_connections(self);
        return self.write_operations(operations);
    }

    fn write_operations(self: *State, operations: []Operation) usize {
        var count: usize = 0;
        var changed = self.connections.changed;
        while (changed.take_first()) |index| {
            const slot = self.connections.change(index);
            for (0..limits.operations_per_connection_max) |_| {
                // The connection stays among those that changed, so the next turn asks it again.
                if (count == operations.len) return count;
                const endpoint = &self.config.endpoints[slot.endpoint];
                operations[count] = slot.next_operation(index, endpoint, self.now.monotonic_ns, self.config.connect_ns) orelse break;
                count += 1;
            }
            self.connections.settle(index, self.config.idle_probe_ns);
        }
        return count;
    }

    /// Runs one step of one login's keys, so that a login does not hold up the loop.
    fn derive(self: *State) void {
        const index = self.connections.deriving.first() orelse return;
        self.connections.change(index).connection.derive();
    }

    /// Notes how an operation ended. `turn` then has work, unless a send took all that its connection had.
    pub fn complete(self: *State, id: connection_slot.OperationId, result: *const connection_slot.Result, now_ns: u64) void {
        self.see(now_ns);
        switch (id.kind) {
            .resolve, .connect => connect.complete_opening(self, id.connection, result),
            .receive, .close => self.connections.change(id.connection).complete(id.kind, result),
            .send => self.connections.complete_send(id.connection, result),
        }
    }

    /// When `take` or `turn` has something next, or null. The time has passed when one of them has it now.
    pub fn deadline(self: *const State) ?u64 {
        // The next turn looks at what changed since the last one.
        if (self.has_event() or !self.connections.changed.is_empty() or !self.connections.deriving.is_empty()) return self.now.monotonic_ns;
        var least = @min(self.deadline_ns, self.connections.next_due());
        if (!self.is_closing and self.has_free_session()) least = @min(least, self.next_start());
        return if (least == never) null else least;
    }

    /// When a connection can start that waits for its time.
    fn next_start(self: *const State) u64 {
        var can_start: std.EnumSet(ServerRole) = .initEmpty();
        for (self.sessions()) |*slot| if (slot.is_free()) can_start.insert(slot.role);
        const now_ns = self.now.monotonic_ns;
        const retry_at_ns = self.reconnect.retry_at_ns;
        const primary_ns = if (can_start.contains(.primary) and retry_at_ns > now_ns) retry_at_ns else never;
        const replica_ns = if (can_start.contains(.replica)) self.replicas.next_try(now_ns) orelse never else never;
        return @min(primary_ns, replica_ns);
    }

    /// Whether an event waits that the program does not have.
    fn has_event(self: *const State) bool {
        return !self.ended.is_empty() or self.credential.ask == .due or self.connections.stashed.count > 0;
    }

    /// The next event, or null. What the last one held is not valid after this.
    pub fn take(self: *State) ?Event {
        self.release_taken();
        if (self.credential.ask == .due) {
            self.credential.ask = .taken;
            return .{ .handle = .none, .token = 0, .kind = .credential_wanted };
        }
        while (self.connections.unread.first()) |index| self.read(index);
        const first = self.connections.stashed.first() orelse return self.take_ended();
        const stash = &self.connections.get(first).stash.?;
        if (self.ended.first) |index| if (self.memory.requests[index].end.order < stash.order) return self.take_ended();
        self.connections.stashed.pop();
        self.taken = .{ .connection = first };
        return stash.event;
    }

    /// Reads the connection up to its next event, when it holds none, and starts its end when it is due.
    fn read(self: *State, index: u8) void {
        const slot = self.connections.get(index);
        // A connection that closes takes its writer back.
        if (slot.stash) |*stash| if (stash.event.kind == .copy_writable and !slot.connection.copy_writer.internal.is_given()) {
            self.connections.drop_stash(index);
        };
        work.advance(self, index);
        self.connections.unread.remove(index);
    }

    fn take_ended(self: *State) ?Event {
        const index = self.ended.pop(self.memory.requests) orelse return null;
        self.taken = .{ .request = index };
        return event_of(&self.memory.requests[index]);
    }

    /// The place of a new event among all of them.
    pub fn next_order(self: *State) u64 {
        self.events_made += 1;
        return self.events_made;
    }

    fn release_taken(self: *State) void {
        switch (self.taken) {
            .nothing => {},
            .request => |index| return self.free_taken(index),
            .connection => |index| {
                const slot = self.connections.change(index);
                const stash = &slot.stash.?;
                const index_of_request = stash.request;
                const is_final = stash.is_final;
                const is_copy = stash.event.kind == .copy_writable;
                slot.stash = null;
                if (is_final) return self.free_taken(index_of_request);
                const request = &self.memory.requests[index_of_request];
                const waits = request.flow == .manual and !slot.wants_more;
                if (is_copy) {
                    slot.release_copy_writer(waits);
                } else if (waits and request.stop == null and !self.is_closing) {
                    slot.paused_by = index_of_request;
                }
                slot.wants_more = false;
            },
        }
        self.taken = .nothing;
    }

    fn free_taken(self: *State, index: Index) void {
        self.taken = .nothing;
        self.free(index);
    }

    /// The final event of a request that ended without the word of a connection.
    fn event_of(slot: *const RequestSlot) Event {
        const end = &slot.end;
        return .{ .handle = @enumFromInt(slot.id), .token = slot.token, .kind = if (end.cause) |cause|
            .{ .failed = .{ .cause = cause, .outcome = end.outcome, .server = null, .span = &slot.span } }
        else
            .{ .done = .{ .outcome = end.outcome, .rows_affected = 0, .warning = null, .span = &slot.span } } };
    }

    /// Whether a request has no final event yet.
    pub fn has_requests(self: *const State) bool {
        for (self.memory.requests) |*slot| {
            switch (slot.phase) {
                .queued, .sent, .ending, .listening => return true,
                .free, .open, .ended => {},
            }
        }
        return false;
    }

    pub fn free(self: *State, index: Index) void {
        assert(self.memory.requests[index].phase == .ended);
        self.memory.requests[index].reset();
        // The next request takes this slot, because the processor still has it in its cache.
        self.unused.push_first(self.memory.requests, index);
    }

    /// Ends a request that no connection has, or that its connection gives no event for.
    pub fn end_request(self: *State, index: Index, cause: ?core.Cause, outcome: core.Outcome) void {
        const slot = &self.memory.requests[index];
        assert(slot.phase != .free and slot.phase != .ended);
        slot.phase = .ended;
        slot.end = .{ .cause = cause, .outcome = outcome, .order = self.next_order() };
        pool_log.on_request_ended(self, slot, 0);
        if (slot.transaction.is_silent) return self.free(index);
        self.ended.push(self.memory.requests, index);
    }

    /// The slot that the program's handle names, when its request or its transaction goes on.
    pub fn find(self: *const State, id: u64) ?*RequestSlot {
        const index = RequestSlot.index_of(id);
        if (index >= self.memory.requests.len) return null;
        const slot = &self.memory.requests[index];
        return if (slot.id == id and slot.phase != .free and slot.phase != .ended) slot else null;
    }

    /// Ends each request and each connection. Only `take` and `turn` have work after this, until `is_closed`.
    pub fn close(self: *State, now_ns: u64) void {
        self.see(now_ns);
        if (self.is_closing) return;
        self.is_closing = true;
        stop.end_all(self);
        connect.close_all(self);
        self.deadline_ns = never;
        self.keys.wipe();
        self.credential.wipe();
        self.credential.ask = .none;
    }

    pub fn is_closed(self: *const State) bool {
        if (!self.is_closing) return false;
        for (self.connections.all()) |*slot| {
            if (slot.phase != .closed) return false;
        }
        return true;
    }

    /// Whether this is the place of the connection that hears notifications.
    pub fn is_listener(self: *const State, index: usize) bool {
        return index == (self.memory.listener orelse return false);
    }

    pub fn has_names(self: *const State) bool {
        for (self.config.endpoints) |*endpoint| if (endpoint.host == .name) return true;
        return false;
    }

    pub fn status(self: *const State) Status {
        var found: Status = .{
            .idle = 0,
            .busy = 0,
            .starting = 0,
            .queued = 0,
            .transactions = 0,
            .wants_credential = self.credential.ask != .none,
            .token_demand = self.credential.demand.view(),
            .last_failure = self.last_failures.getPtrConst(.primary).view(),
        };
        found.replicas.last_failure = self.last_failures.getPtrConst(.replica).view();
        for (self.sessions(), 0..) |*slot, index| {
            if (self.is_listener(index)) {
                found.is_listener_ready = slot.is_ready and slot.phase == .open;
                continue;
            }
            switch (slot.role) {
                .primary => add_connection(&found, slot),
                .replica => add_connection(&found.replicas, slot),
            }
        }
        for (self.memory.requests) |*slot| {
            found.queued += @intFromBool(slot.is_in_queue());
            found.transactions += @intFromBool(slot.phase == .open);
        }
        return found;
    }

    fn add_connection(found: anytype, slot: *const ConnectionSlot) void {
        const is_idle = slot.is_available();
        found.idle += @intFromBool(is_idle);
        found.busy += @intFromBool(slot.is_ready and slot.phase == .open and !is_idle);
        found.starting += @intFromBool(slot.is_starting());
    }
};
