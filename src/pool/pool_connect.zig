//! How the connections of a pool start and end, and how one carries the cancel of another (docs/design.md §8, §9
//! and §10).
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const scram = @import("scram");
const tls = @import("tls");
const client_identity = @import("client_identity.zig");
const config_module = @import("config.zig");
const connection_slot = @import("connection_slot.zig");
const constants = @import("constants.zig");
const listen = @import("pool_listen.zig");
const pool_log = @import("pool_log.zig");
const pool_options = @import("pool_options.zig");
const replicate = @import("pool_replicate.zig");
const request_slot = @import("request_slot.zig");
const stop = @import("pool_stop.zig");
const ConnectCause = connection_slot.ConnectCause;
const ConnectionSlot = connection_slot.ConnectionSlot;
const State = @import("pool_state.zig").State;
const never = request_slot.never;

/// Starts the connections to the primary that the pool lacks. While no server works, one connection tries at a time.
/// `pool_replica.zig` starts those to the replicas, and `pool_replicate.zig` that of a replication.
pub fn start_connections(state: *State) void {
    if (state.is_closing or state.now.monotonic_ns < state.reconnect.retry_at_ns or !state.has_free_session()) return;
    const starting_max = if (state.reconnect.failures > 0) 1 else state.memory.handshakes.len;
    var starting: usize = 0;
    for (state.sessions()) |*slot| starting += @intFromBool(slot.role == .primary and slot.is_starting());
    for (state.sessions(), 0..) |*slot, index| {
        if (starting >= starting_max) return;
        if (slot.role != .primary or !slot.is_free()) continue;
        if (!start_slot(state, state.connections.change(index), state.reconnect.endpoint, state.reconnect.round)) return;
        starting += 1;
    }
}

/// Starts the connection of a free slot. False when the pool has nothing to log in with, or no memory for one more
/// handshake.
pub fn start_slot(state: *State, slot: *ConnectionSlot, endpoint: u8, round: u32) bool {
    if (!state.credential.is_ready(state.now.monotonic_ns)) {
        state.credential.want();
        return false;
    }
    free_handshake(state, slot);
    slot.reset();
    slot.handshake = claim_handshake(state, slot.role) orelse return false;
    slot.round = round;
    start(state, slot, endpoint);
    return true;
}

/// Each kind of connection has its own memory for handshakes. So a server that does not answer holds up only its own kind.
fn claim_handshake(state: *State, role: connection_slot.Role) ?u8 {
    const memory = &state.memory;
    const cancels_start = memory.handshakes.len - memory.cancels;
    const replicas_end = cancels_start - @intFromBool(memory.replicator != null);
    const replicas_start = replicas_end - memory.replica_handshakes;
    const first, const last = switch (role) {
        .primary => .{ 0, replicas_start },
        .replica => .{ replicas_start, replicas_end },
        .replication => .{ replicas_end, cancels_start },
    };
    for (memory.is_handshake_used[first..last], first..) |*is_used, index| {
        if (is_used.*) continue;
        is_used.* = true;
        return @intCast(index);
    }
    return null;
}

/// The handshake is over, so another connection can have its memory.
pub fn free_handshake(state: *State, slot: *ConnectionSlot) void {
    const handshake = slot.handshake orelse return;
    slot.handshake = null;
    state.memory.is_handshake_used[handshake] = false;
    client_identity.release(state, slot);
}

/// Whether the slot is the one connection that receives notifications.
fn is_listener(state: *const State, slot: *const ConnectionSlot) bool {
    const index = state.memory.listener orelse return false;
    return slot == state.connections.get(index);
}

fn start(state: *State, slot: *ConnectionSlot, endpoint: u8) void {
    assert(slot.phase == .closed);
    slot.endpoint = endpoint;
    slot.started_ns = state.now.monotonic_ns;
    slot.connection = .init(&.{
        .input = slot.input,
        .output = slot.output,
        .statements = state.memory.statements,
        .hears_notifications = is_listener(state, slot),
        .hears_notices = state.log.entries.len > 0 and !slot.is_canceler,
        .replication = if (slot.role == .replication) &state.replicator.replication else null,
    });
    switch (state.config.endpoints[endpoint].host) {
        .name => slot.phase = .resolving,
        .address => |address| {
            slot.addresses[0] = address;
            slot.address_count = 1;
            slot.phase = .connecting;
        },
        // There is one place to try, as with one address.
        .socket_directory => {
            slot.address_count = 1;
            slot.phase = .connecting;
        },
    }
}

/// The end of a resolve or of a connect.
pub noinline fn complete_opening(state: *State, index: u8, result: *const connection_slot.Result) void {
    const slot = state.connections.change(index);
    assert(slot.opening_in_flight);
    slot.opening_in_flight = false;
    switch (slot.phase) {
        .closed, .open => unreachable,
        .closing => {
            if (result.* == .connected) slot.has_socket = true;
            slot.finish_closing();
        },
        .resolving => {
            const addresses = if (result.* == .resolved) result.resolved else &.{};
            if (addresses.len == 0) return fail_start(state, index, .resolve, null);
            slot.address_count = @intCast(@min(addresses.len, slot.addresses.len));
            @memcpy(slot.addresses[0..slot.address_count], addresses[0..slot.address_count]);
            slot.phase = .connecting;
        },
        .connecting => {
            if (result.* != .connected) {
                if (slot.address + 1 == slot.address_count) return fail_start(state, index, .connect, null);
                slot.address += 1;
                return;
            }
            slot.has_socket = true;
            slot.phase = .open;
            slot.limit_ns = state.now.monotonic_ns +| state.config.startup_ns;
            open_session(state, slot) catch return fail_start(state, index, .tls, null);
        },
    }
}

const OpenError = error{ Invalid, NoSpaceLeft, ZeroByteInText };

/// Starts the session, or the message that cancels another one.
fn open_session(state: *State, slot: *ConnectionSlot) OpenError!void {
    const security = try secure(state, slot);
    if (slot.cancels) |target| {
        try slot.connection.open_cancel(security, &state.connections.get(target).connection.cancel_key().?);
    } else {
        try slot.connection.open(&.{
            .security = security,
            .login = log_in(state, slot),
            .user = state.config.user,
            .database = state.config.database,
            .application_name = state.config.application_name,
            .statement_timeout_ms = state.config.statement_timeout_ms,
            .server_options = state.config.server_options,
            .settings = state.config.settings,
            .protocol_min = @intFromEnum(state.config.protocol_min),
            .replicates = slot.role == .replication,
            .needed_settings = if (slot.role == .replication) state.replicator.replication.needed_settings() else &.{},
        });
    }
    slot.has_session = true;
}

fn secure(state: *State, slot: *ConnectionSlot) error{Invalid}!connection.Security {
    const trust = state.config.trust(&state.config.endpoints[slot.endpoint]) orelse return .cleartext;
    slot.identity = state.identity;
    try slot.session.init(&.{
        .crypto = state.crypto,
        .trust = trust,
        .start = state.config.tls_start,
        .unix_seconds = state.now.unix_seconds,
        .memory = &state.memory.handshakes[slot.handshake.?],
        .identity = if (state.identity) |identity| &state.memory.identities[identity] else null,
    });
    return .{ .tls = &slot.session };
}

fn log_in(state: *State, slot: *ConnectionSlot) connection.Login {
    const credential = &state.credential;
    slot.credential_generation = credential.generation;
    const login = switch (state.config.auth) {
        // The server says nothing of a certificate that it takes, as it says nothing to a user that it trusts.
        .trust, .certificate => return .trust,
        .scram => |*login| login,
        .token => |token| return switch (token.form) {
            .oauth => .{ .oauth = .{ .token = &credential.text, .demand = &credential.demand } },
            .password_in_clear_text => .{ .clear_text = &credential.text },
        },
    };
    var entropy: [scram.constants.entropy_bytes]u8 = undefined;
    state.crypto.random.bytes(&entropy);
    slot.exchange = .init(&.{
        .crypto = state.crypto,
        .password = &credential.text,
        .cache = &state.keys,
        .is_binding_required = login.is_binding_required,
        .iterations_min = login.iterations_min,
        .iterations_max = login.iterations_max,
        .entropy = entropy,
    });
    return .{ .scram = &slot.exchange };
}

/// Starts a session with each endpoint in memory, and drops it. So a configuration that can never work fails now.
pub fn check_start(state: *State) config_module.InitError!void {
    state.now.unix_seconds = constants.unix_seconds_unread;
    const slot = state.connections.change(0);
    const sql_bytes = state.config.session_sql.len + connection.limits.statement_overhead_bytes_max;
    if (pool_options.output_bytes_least(sql_bytes) > slot.output.len) return error.TextsTooLong;
    for (0..state.config.endpoints.len) |endpoint| {
        slot.handshake = 0;
        slot.endpoint = @intCast(endpoint);
        slot.connection = .init(&.{ .input = slot.input, .output = slot.output, .statements = state.memory.statements });
        open_session(state, slot) catch |err| return switch (err) {
            error.Invalid => error.InvalidTls,
            error.NoSpaceLeft => error.TextsTooLong,
            error.ZeroByteInText => error.InvalidText,
        };
        slot.connection.close(.closed);
        slot.* = .init(slot.input, slot.output);
        assert(slot.role == .primary);
    }
}

/// The connection did not start a session, or its cancel is over. `closed` says why, when a session did.
fn fail_start(state: *State, index: u8, cause: ConnectCause, closed: ?*const connection.Closed) void {
    const slot = state.connections.change(index);
    if (slot.is_canceler) {
        pool_log.on_cancel_over(state, index, cause);
    } else if (!state.is_closing) {
        state.last_failures.getPtr(slot.role).found = .{ .endpoint = slot.endpoint, .cause = cause, .has_error = false, .tls = null };
        if (closed) |end| keep_reason(state, slot, end);
        const random = state.crypto.random.int(u64);
        switch (slot.role) {
            .primary => state.reconnect.fail(slot.round, random, state.now.monotonic_ns),
            .replica => state.replicas.fail(slot.endpoint, slot.round, random, state.now.monotonic_ns),
            .replication => state.replicator.reconnect.fail(slot.round, random, state.now.monotonic_ns),
        }
        pool_log.on_start_failed(state, index, cause, closed);
    }
    slot.start_closing(state.now.monotonic_ns);
}

/// Why the server is not the one that the connection is for, or null.
fn refuse_server(state: *const State, slot: *const ConnectionSlot) ?ConnectCause {
    const settings = &slot.connection.settings;
    return switch (slot.role) {
        .primary, .replication => if (state.config.require == .primary and (settings.is_standby or settings.is_read_only)) .not_primary else null,
        .replica => if (settings.is_standby) null else .not_replica,
    };
}

/// The session takes requests from now on, when its server is the right one. That of a replication asks for its changes first,
/// and it has the rest of `Config.startup_ns` for that.
pub fn on_started(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    assert(!slot.is_canceler);
    if (refuse_server(state, slot)) |cause| {
        fail_start(state, index, cause, null);
        return slot.connection.close(.closed);
    }
    free_handshake(state, slot);
    if (slot.role == .replication) return replicate.on_started(state, index);
    if (state.config.session_sql.len == 0 or is_listener(state, slot)) return make_ready(state, index);
    // It has the rest of `Config.startup_ns`.
    slot.own = .session_sql;
    slot.bundle = .{ .kind = .script, .script = state.config.session_sql };
    slot.connection.submit(&slot.bundle);
}

/// The SQL at the start of the session has ended. When the session ended with it, `on_closed` says why.
pub fn on_session_sql_ended(state: *State, index: u8, ended: *const connection.Ended) void {
    const slot = state.connections.change(index);
    assert(!slot.is_ready);
    if (slot.connection.is_closing()) return;
    if (ended.cause == null) return make_ready(state, index);
    fail_start(state, index, .session_sql, &.{ .cause = .server, .server = ended.server, .tls = null });
    slot.connection.close(.closed);
}

/// The session does what it is for from now on.
pub fn make_ready(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    slot.is_ready = true;
    slot.limit_ns = never;
    slot.idle_since_ns = state.now.monotonic_ns;
    const age_ns = state.config.connection_age_ns;
    const jitter_ns = state.crypto.random.int(u64) % (age_ns / constants.age_jitter_divisor + 1);
    // A new session loses the notifications that come before it listens, and that of a replication gets the last changes again.
    if (!is_listener(state, slot) and slot.role != .replication) slot.retire_at_ns = state.now.monotonic_ns +| (age_ns - jitter_ns);
    state.last_failures.getPtr(slot.role).found = null;
    switch (slot.role) {
        .primary => state.reconnect.succeed(),
        .replica => state.replicas.succeed(slot.endpoint),
        .replication => state.replicator.reconnect.succeed(),
    }
    pool_log.on_opened(state, index);
}

/// The session is over, and each of its requests has its end.
pub fn on_closed(state: *State, index: u8, closed: *const connection.Closed) void {
    const slot = state.connections.change(index);
    slot.has_session = false;
    slot.stop_at_ns = never;
    slot.own = .none;
    slot.needs_rollback = false;
    slot.is_cancel_over = !slot.connection.has_asked or (closed.cause == .ended and !slot.has_failed);
    assert(slot.cancel != .wanted);
    // A cancel names one session, so it can not hit the next one. This slot does not wait for it.
    if (slot.cancel == .carried_by) state.connections.change(slot.cancel.carried_by).cancels = null;
    slot.cancel = .none;
    if (slot.transaction) |owner| {
        slot.transaction = null;
        const transaction = &state.memory.requests[owner];
        transaction.connection = null;
        stop.lose_transaction(state, transaction, .connection);
    }
    if (is_listener(state, slot)) listen.lose(state);
    if (slot.is_ready) {
        slot.is_ready = false;
        if (closed.cause != .closed) lose(state, slot);
        pool_log.on_ended(state, index, closed);
    } else if (closed.cause != .closed) {
        if (is_credential_refused(slot, closed)) state.credential.refuse(slot.credential_generation);
        fail_start(state, index, cause_of(slot.role, closed.cause), closed);
    }
    if (slot.role == .replication) replicate.on_closed(state, index, closed);
    slot.start_closing(state.now.monotonic_ns);
}

/// Whether the replica of the connection became a primary.
pub fn is_promoted(slot: *const ConnectionSlot) bool {
    return slot.role == .replica and !slot.connection.settings.is_standby;
}

/// The session does not say any more that its endpoint works.
fn lose(state: *State, slot: *const ConnectionSlot) void {
    const random = state.crypto.random.int(u64);
    switch (slot.role) {
        .primary => state.reconnect.lose(random, state.now.monotonic_ns),
        .replica => state.replicas.lose(slot.endpoint, random, state.now.monotonic_ns),
        .replication => state.replicator.reconnect.lose(random, state.now.monotonic_ns),
    }
}

/// Whether the server ended the login because of what the client showed. `auth_failed` in PostgreSQL's auth.c gives
/// these two codes. A server that never asked has another reason, such as a user that has no line in its pg_hba.conf.
fn is_credential_refused(slot: *const ConnectionSlot, closed: *const connection.Closed) bool {
    const found = closed.server orelse return false;
    if (slot.is_canceler or !slot.connection.has_shown_credential()) return false;
    return found.sqlstate == .invalid_password or found.sqlstate == .invalid_authorization_specification;
}

fn keep_reason(state: *State, slot: *const ConnectionSlot, closed: *const connection.Closed) void {
    const last = state.last_failures.getPtr(slot.role);
    last.found.?.tls = closed.tls;
    last.found.?.has_error = closed.server != null;
    if (closed.server != null) last.server_error = slot.connection.server_error;
}

fn cause_of(role: connection_slot.Role, cause: connection.CloseCause) ConnectCause {
    return switch (cause) {
        .ended => .ended,
        .server => .server,
        .protocol, .encoding => .protocol,
        // Before a session is ready, only the SQL at its start can leave a transaction open.
        .unusable => if (role == .replication) .replication else .session_sql,
        .authentication => .authentication,
        .version => .version,
        .tls_refused => .tls_refused,
        .tls => .tls,
        .deadline => .timeout,
        .closed => unreachable,
    };
}

/// What the connection waits for did not come in time.
pub fn on_limit(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    switch (slot.phase) {
        .closed => unreachable,
        .resolving => fail_start(state, index, .resolve, null),
        .connecting => {
            if (slot.address + 1 == slot.address_count) return fail_start(state, index, .connect, null);
            slot.address += 1;
            slot.tries_next_address = true;
            slot.start_closing(state.now.monotonic_ns);
        },
        .open => {
            if (slot.own == .replication) return replicate.on_status_due(state, index);
            slot.limit_ns = never;
            if (slot.role == .replication and replicate.waits_for_slot(state)) return;
            slot.is_probe_lost = slot.own == .probe;
            slot.close(.deadline, state.now.monotonic_ns);
        },
        // The close goes out with the next operations.
        .closing => {},
    }
}

/// Starts the cancels that connections want, and ends those that nobody needs any more.
pub fn run_cancels(state: *State) void {
    if (state.connections.in_cancel.is_empty()) return;
    for (state.sessions().len..state.connections.all().len) |index| {
        follow_cancel(state, @intCast(index));
        if (state.connections.get(index).is_free()) start_cancel(state, @intCast(index));
    }
    // A connection whose cancel is over can take a request again, or start.
    state.connections.note_changed();
}

fn start_cancel(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    assert(slot.is_free() and slot.cancels == null);
    if (state.is_closing) return;
    const target = for (state.sessions(), 0..) |*target, target_index| {
        if (target.cancel == .wanted) break target_index;
    } else return;
    const canceled = state.connections.change(target);
    slot.reset();
    const first = state.memory.handshakes.len - state.memory.cancels;
    slot.handshake = @intCast(first + index - state.sessions().len);
    slot.is_canceler = true;
    slot.cancels = @intCast(target);
    canceled.cancel = .{ .carried_by = index };
    start(state, slot, canceled.endpoint);
    // The server of this name can have more than one address, and only one of them has the session.
    slot.addresses[0] = canceled.current_address();
    slot.address_count = 1;
    slot.phase = .connecting;
}

fn follow_cancel(state: *State, index: u8) void {
    const slot = state.connections.get(index);
    if (slot.is_free()) {
        const canceled = state.connections.change(slot.cancels orelse return);
        // A cancel that can still act could hit what the session runs next.
        if (!slot.is_cancel_over) stop.retire_canceled(state, canceled);
        canceled.cancel = .none;
        state.connections.change(index).cancels = null;
        return;
    }
    const is_needed = if (slot.cancels) |target| state.connections.get(target).running_count > 0 else false;
    if (!is_needed and !slot.connection.has_asked) end_connection(state, state.connections.change(index));
}

pub fn end_connection(state: *State, slot: *ConnectionSlot) void {
    switch (slot.phase) {
        .closed, .closing => {},
        .resolving, .connecting => slot.start_closing(state.now.monotonic_ns),
        .open => slot.close(.closed, state.now.monotonic_ns),
    }
}

/// Ends each connection of a pool that closes.
pub fn close_all(state: *State) void {
    for (0..state.connections.all().len) |index| {
        const slot = state.connections.change(index);
        slot.paused_by = null;
        slot.tries_next_address = false;
        end_connection(state, slot);
    }
}
