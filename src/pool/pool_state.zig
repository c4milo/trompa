//! The pool, without the types of a program's statements (docs/design.md §9). `pool.zig` gives it its memory.
//!
//! - `pool_submit.zig` takes requests and transactions, and `pool_work.zig` gives them to the connections.
//! - `pool_connect.zig` starts and ends connections, and `pool_stop.zig` ends requests before their time.
//! - `pool_replica.zig` has what is for replicas alone, and `pool_position.zig` asks a server for its place in the log.
//! - `pool_listen.zig` and `pool_replicate.zig` each have one connection that takes no request.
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
const client_identity = @import("client_identity.zig");
const credential_module = @import("credential.zig");
const event_module = @import("event.zig");
const limits = @import("limits.zig");
const log_module = @import("log.zig");
const pool_log = @import("pool_log.zig");
const pool_status = @import("pool_status.zig");
const replica = @import("pool_replica.zig");
const replicate = @import("pool_replicate.zig");
const request_slot = @import("request_slot.zig");
const stop = @import("pool_stop.zig");
const work = @import("pool_work.zig");
const Config = config_module.Config;
const ConnectFailure = pool_status.ConnectFailure;
const ConnectionSlot = connection_slot.ConnectionSlot;
const Role = connection_slot.Role;
const Event = event_module.Event;
const Index = request_slot.Index;
const LastFailure = pool_status.LastFailure;
const List = request_slot.List;
const Now = event_module.Now;
const Operation = connection_slot.Operation;
const Reconnect = @import("reconnect.zig").Reconnect;
const ReplicaChoice = @import("replica_choice.zig").ReplicaChoice;
const RequestSlot = request_slot.RequestSlot;
const ServerRole = event_module.ServerRole;
const never = request_slot.never;

pub const Memory = struct {
    statements: []const value.Description,
    /// How many of the connections carry a cancel. They are the last ones.
    cancels: usize,
    /// The connections that take requests from the two queues: those to the primary, and behind them those to replicas.
    queue_count: usize,
    replica_count: usize = 0,
    /// The connection that receives notifications, and behind it the one of a replication.
    listener: ?u8 = null,
    replicator: ?u8 = null,
    /// One for each table that the program can replicate.
    links: []connection.TableLink = &.{},
    /// One for each connection to the primary that can start at one time, then those for the replicas, then one for a
    /// replication, and then one for each connection that carries a cancel.
    handshakes: []tls.HandshakeMemory,
    replica_handshakes: usize = 0,
    is_handshake_used: []bool,
    requests: []RequestSlot,
    log_entries: []log_module.LogEntry,
    /// What `Failure.connect` of the last event points to.
    failure_copy: *pool_status.FailureCopy,
    credential: []u8,
    identities: []tls.Identity,
};

/// Which connections are for what. That of a listener and that of a replication are in none of these.
const Places = struct {
    primaries: ConnectionSet,
    replicas: ConnectionSet,
    cancelers: ConnectionSet,

    fn init(memory: *const Memory, connection_count: usize) Places {
        const replicas_start = memory.queue_count - memory.replica_count;
        return .{
            .primaries = .range(0, replicas_start),
            .replicas = .range(replicas_start, memory.queue_count),
            .cancelers = .range(connection_count - memory.cancels, connection_count),
        };
    }
};

pub const State = struct {
    memory: Memory,
    connections: Connections,
    places: Places,
    config: Config,
    crypto: stdx.crypto.Context,
    credential: credential_module.Credential,
    keys: scram.KeyCache = .{},
    /// Which of `Memory.identities` a new handshake shows. Null for a pool that has no certificate.
    identity: ?u8 = null,
    reconnect: Reconnect,
    replicas: ReplicaChoice,
    replicator: replicate.Replicator,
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

    last_failures: std.EnumArray(Role, LastFailure) = .initFill(.{}),
    log: log_module.Log,

    /// Starts where it lies, and does not move after this. The first `turn` starts the connections. `slots` has the
    /// connections that run requests, and then those that carry a cancel.
    pub fn init(self: *State, memory: *const Memory, slots: []ConnectionSlot, config: *const Config, crypto: stdx.crypto.Context) config_module.InitError!void {
        try config.check();
        try config.check_replicas(memory.replica_count);
        const reconnect: Reconnect = .{ .endpoint_count = @intCast(config.endpoints.len), .wait_ns_min = config.backoff_ns_min, .wait_ns_max = config.backoff_ns_max };
        self.* = .{
            .memory = memory.*,
            .connections = .init(slots),
            .places = .init(memory, slots.len),
            .config = config.*,
            .crypto = crypto,
            .log = .{ .entries = memory.log_entries },
            .credential = .init(memory.credential, &config.auth),
            .reconnect = reconnect,
            .replicator = .{ .reconnect = reconnect },
            .replicas = .{ .endpoint_count = @intCast(config.endpoints.len), .wait_ns_min = config.backoff_ns_min, .wait_ns_max = config.backoff_ns_max },
        };
        @memset(memory.is_handshake_used, false);
        for (slots[memory.queue_count - memory.replica_count .. memory.queue_count]) |*slot| slot.role = .replica;
        if (memory.replicator) |index| slots[index].role = .replication;
        for (memory.requests, 0..) |_, index| self.unused.push(memory.requests, @intCast(index));
        try client_identity.init(self);
        errdefer client_identity.wipe(self);
        try connect.check_start(self);
    }

    pub fn set_password(self: *State, password: []const u8) credential_module.PasswordError!void {
        if (self.config.auth != .scram) return error.LoginTakesNoPassword;
        try scram.check_password(password);
        self.keep_credential(password, null);
    }

    pub fn set_token(self: *State, token: []const u8, bytes_max: usize, valid_until_ns: ?u64) credential_module.TokenError!void {
        const form = switch (self.config.auth) {
            .trust, .certificate, .scram => return error.LoginTakesNoToken,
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

    /// The connections that have a session of their own. Those to the primary come first, then those to replicas, then the
    /// one that receives notifications, and then the one of a replication.
    pub fn sessions(self: *const State) []const ConnectionSlot {
        const slots = self.connections.all();
        return slots[0 .. slots.len - self.memory.cancels];
    }

    /// Whether a connection can start. That of a replication starts only while there is one.
    pub fn has_free_session(self: *const State) bool {
        const index = self.connections.free.first() orelse return false;
        if (index == self.memory.replicator) return replicate.wants_connection(self);
        return index < self.sessions().len;
    }

    /// The connections for which a request waits.
    pub fn with_requests(self: *const State) ConnectionSet {
        var found: ConnectionSet = .{};
        if (!self.queue.is_empty()) found = self.places.primaries;
        if (!self.replica_queue.is_empty()) found = found.with(self.places.replicas);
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
        const is_rare = self.has_rare_work();
        if (is_rare) self.do_rare_work();
        work.dispatch(self);
        if (is_rare) self.start_connections();
        return self.write_operations(operations);
    }

    /// Whether a connection can have to start, to log in or to cancel, or a request waits for a replica. A session whose cancel
    /// runs is not steady. The code for all this stays out of the turns that have none of it, because the processor reads the
    /// code of a short turn faster.
    fn has_rare_work(self: *const State) bool {
        return !self.connections.unsteady.without(self.places.cancelers).is_empty() or !self.replica_queue.is_empty();
    }

    noinline fn do_rare_work(self: *State) void {
        self.derive();
        connect.run_cancels(self);
        replica.use_primary(self);
    }

    noinline fn start_connections(self: *State) void {
        connect.start_connections(self);
        replica.start_connections(self);
        replicate.start_connection(self);
    }

    fn write_operations(self: *State, operations: []Operation) usize {
        var count: usize = 0;
        var changed = self.connections.changed;
        while (changed.take_first()) |index| {
            const slot = self.connections.change(index);
            const left = operations[count..];
            // A connection for which the caller has no place stays among those that changed, so the next turn asks it again.
            count += (if (slot.phase == .open) write_of_session(slot, index, left) else self.write_of_other(slot, index, left)) orelse return operations.len;
            self.connections.settle(index, self.config.idle_probe_ns);
        }
        return count;
    }

    /// Writes the operations of a connection that has a session, and returns their count. Null when it filled `operations`:
    /// the connection can need more.
    fn write_of_session(slot: *ConnectionSlot, index: u8, operations: []Operation) ?usize {
        var count: usize = 0;
        if (count == operations.len) return null;
        if (slot.next_send()) |bytes| {
            operations[count] = .{ .id = .{ .connection = index, .kind = .send }, .kind = .{ .send = bytes } };
            count += 1;
            if (count == operations.len) return null;
        }
        if (slot.next_receive()) |buffer| {
            operations[count] = .{ .id = .{ .connection = index, .kind = .receive }, .kind = .{ .receive = buffer } };
            count += 1;
        }
        return count;
    }

    /// The same for one that has none.
    noinline fn write_of_other(self: *State, slot: *ConnectionSlot, index: u8, operations: []Operation) ?usize {
        const endpoint = &self.config.endpoints[slot.endpoint];
        for (operations, 0..) |*operation, count| {
            operation.* = slot.next_operation(index, endpoint, self.now.monotonic_ns, self.config.connect_ns) orelse return count;
        }
        return null;
    }

    /// Runs one step of one login's keys, so that a login does not hold up the loop.
    fn derive(self: *State) void {
        const index = self.connections.deriving.first() orelse return;
        self.connections.change(index).connection.derive();
    }

    /// Notes how an operation ended. `turn` then has work, unless a send took all that its connection had.
    /// The driver knows the kind of most operations where it calls this, so the call becomes that one case.
    pub inline fn complete(self: *State, id: connection_slot.OperationId, result: *const connection_slot.Result, now_ns: u64) void {
        self.see(now_ns);
        switch (id.kind) {
            .resolve, .connect => connect.complete_opening(self, id.connection, result),
            .receive => self.connections.change(id.connection).complete_receive(if (result.* == .received) result.received else null),
            .send => self.connections.complete_send(id.connection, if (result.* == .sent) result.sent else null),
            .close => self.connections.change(id.connection).complete_close(),
        }
    }

    /// When `take` or `turn` has something next, or null. The time has passed when one of them has it now.
    pub fn deadline(self: *const State) ?u64 {
        return if (self.has_event()) self.now.monotonic_ns else self.turn_deadline();
    }

    /// The same for `turn` alone.
    pub fn turn_deadline(self: *const State) ?u64 {
        // The next turn looks at what changed since the last one.
        if (!self.connections.changed.is_empty() or !self.connections.deriving.is_empty()) return self.now.monotonic_ns;
        var least = @min(self.deadline_ns, self.connections.first_due_ns);
        if (!self.is_closing and self.has_free_session()) least = @min(least, self.next_start());
        return if (least == never) null else least;
    }

    /// When a connection can start that waits for its time.
    fn next_start(self: *const State) u64 {
        var can_start: std.EnumSet(Role) = .initEmpty();
        for (self.sessions()) |*slot| if (slot.is_free()) can_start.insert(slot.role);
        const now_ns = self.now.monotonic_ns;
        const retry_at_ns = self.reconnect.retry_at_ns;
        const primary_ns = if (can_start.contains(.primary) and retry_at_ns > now_ns) retry_at_ns else never;
        const replica_ns = if (can_start.contains(.replica)) self.replicas.next_try(now_ns) orelse never else never;
        const replication_retry_ns = self.replicator.reconnect.retry_at_ns;
        const replication_ns = if (replicate.wants_connection(self) and replication_retry_ns > now_ns) replication_retry_ns else never;
        return @min(primary_ns, replica_ns, replication_ns);
    }

    /// Whether an event waits that the program does not have.
    pub fn has_event(self: *const State) bool {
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
        const first = self.connections.stashed.first() orelse return if (self.ended.is_empty()) null else self.take_ended();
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

    fn take_ended(self: *State) Event {
        const index = self.ended.pop(self.memory.requests).?;
        self.taken = .{ .request = index };
        const slot = &self.memory.requests[index];
        return event_of(slot, pool_status.explain(self, slot));
    }

    /// The place of a new event among all of them.
    pub fn next_order(self: *State) u64 {
        self.events_made += 1;
        return self.events_made;
    }

    /// Frees the request with this number when the program has its final event. What the event holds is not valid after
    /// this.
    pub fn release_final(self: *State, id: u64) void {
        const index = switch (self.taken) {
            .nothing => return,
            .request => |index| index,
            .connection => |place| last: {
                const stash = &self.connections.get(place).stash.?;
                if (!stash.is_final) return;
                break :last stash.request;
            },
        };
        if (self.memory.requests[index].id == id) self.release_taken();
    }

    fn release_taken(self: *State) void {
        switch (self.taken) {
            .nothing => {},
            .request => |index| self.free_taken(index),
            .connection => |index| {
                const stash = &self.connections.get(index).stash.?;
                const request = stash.request;
                if (!stash.is_final) return self.release_part(index, request, stash.event.kind == .copy_writable);
                _ = self.connections.end_stash(index);
                self.free_taken(request);
            },
        }
    }

    /// Lets go of an event that is not the last of its request.
    fn release_part(self: *State, place: u8, index: Index, is_copy: bool) void {
        self.taken = .nothing;
        const slot = self.connections.end_stash(place);
        const request = &self.memory.requests[index];
        const waits = request.flow == .manual and !slot.wants_more;
        if (is_copy) {
            slot.release_copy_writer(waits);
        } else if (waits and request.stop == null and !self.is_closing) {
            slot.paused_by = index;
        }
        slot.wants_more = false;
    }

    fn free_taken(self: *State, index: Index) void {
        self.taken = .nothing;
        self.free(index);
    }

    /// The final event of a request that ended without the word of a connection.
    fn event_of(slot: *const RequestSlot, connect_failure: ?*const ConnectFailure) Event {
        const end = &slot.end;
        return .{ .handle = @enumFromInt(slot.id), .token = slot.token, .kind = if (end.cause) |cause|
            .{ .failed = .{ .cause = cause, .outcome = end.outcome, .server = null, .connect = connect_failure, .span = &slot.span } }
        else
            .{ .done = .{ .outcome = end.outcome, .rows_affected = 0, .warning = null, .span = &slot.span } } };
    }

    /// Whether a request has no final event yet.
    pub fn has_requests(self: *const State) bool {
        for (self.memory.requests) |*slot| {
            switch (slot.phase) {
                .queued, .sent, .ending, .listening, .replicating => return true,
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
        client_identity.wipe(self);
    }

    pub fn is_closed(self: *const State) bool {
        if (!self.is_closing) return false;
        for (self.connections.all()) |*slot| {
            if (slot.phase != .closed) return false;
        }
        return true;
    }

    /// Whether this is the place of the connection that receives notifications.
    pub fn is_listener(self: *const State, index: usize) bool {
        return index == (self.memory.listener orelse return false);
    }

    pub fn has_names(self: *const State) bool {
        for (self.config.endpoints) |*endpoint| if (endpoint.host == .name) return true;
        return false;
    }
};
