//! What a pool says of itself: its connections, and why the last ones did not start (docs/design.md §9).
const connection = @import("connection");
const tls = @import("tls");
const connection_slot = @import("connection_slot.zig");
const replicate = @import("pool_replicate.zig");
const ConnectionSlot = connection_slot.ConnectionSlot;
const RequestSlot = @import("request_slot.zig").RequestSlot;
const State = @import("pool_state.zig").State;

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
    /// Whether the connection that receives notifications has a session. While it has none, the program learns nothing.
    is_listener_ready: bool = false,
    /// The replication that goes on. Null: there is none.
    replication: ?replicate.ReplicationStatus = null,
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

/// The last connection of its kind that did not start.
pub const LastFailure = struct {
    found: ?struct { endpoint: u8, cause: connection_slot.ConnectCause, has_error: bool, tls: ?tls.Failure } = null,
    server_error: connection.StoredError = .{},

    pub fn view(self: *const LastFailure) ?ConnectFailure {
        const last = if (self.found) |*found| found else return null;
        return .{
            .endpoint = last.endpoint,
            .cause = last.cause,
            .server = if (last.has_error) self.server_error.view() else null,
            .tls = last.tls,
        };
    }
};

/// A copy for the program, which a connection that fails later does not change.
pub const FailureCopy = struct {
    last: LastFailure,
    failure: ConnectFailure,

    fn copy(self: *FailureCopy, last: *const LastFailure) ?*const ConnectFailure {
        self.last = last.*;
        self.failure = self.last.view() orelse return null;
        return &self.failure;
    }
};

/// Why a request that has ended found no connection until its deadline, or null.
pub fn explain(state: *State, slot: *const RequestSlot) ?*const ConnectFailure {
    if (slot.end.cause != .deadline) return null;
    return state.memory.failure_copy.copy(switch (slot.lacked_server orelse return null) {
        .primary => state.last_failures.getPtrConst(.primary),
        .replica => state.last_failures.getPtrConst(.replica),
    });
}

pub fn status(state: *const State) Status {
    var found: Status = .{
        .idle = 0,
        .busy = 0,
        .starting = 0,
        .queued = 0,
        .transactions = 0,
        .wants_credential = state.credential.ask != .none,
        .token_demand = state.credential.demand.view(),
        .last_failure = state.last_failures.getPtrConst(.primary).view(),
    };
    found.replicas.last_failure = state.last_failures.getPtrConst(.replica).view();
    found.replication = replicate.status(state);
    for (state.sessions(), 0..) |*slot, index| {
        if (state.is_listener(index)) {
            found.is_listener_ready = slot.is_ready and slot.phase == .open;
            continue;
        }
        switch (slot.role) {
            .primary => add_connection(&found, slot),
            .replica => add_connection(&found.replicas, slot),
            .replication => {},
        }
    }
    for (state.memory.requests) |*slot| {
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
