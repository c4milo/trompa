//! The connections of a pool to replicas: where they start, and who answers while there is none (docs/design.md §9,
//! "Replicas").
const connect = @import("pool_connect.zig");
const connection_slot = @import("connection_slot.zig");
const replica_choice = @import("replica_choice.zig");
const ConnectionSlot = connection_slot.ConnectionSlot;
const RequestSlot = @import("request_slot.zig").RequestSlot;
const ServerRole = @import("event.zig").ServerRole;
const State = @import("pool_state.zig").State;

/// Starts the connections to replicas that the pool lacks.
pub fn start_connections(state: *State) void {
    if (state.is_closing or state.memory.replica_count == 0 or !has_free_slot(state)) return;
    var counts = count_connections(state);
    for (state.sessions(), 0..) |*slot, index| {
        if (slot.role != .replica or !slot.is_free()) continue;
        const endpoint = state.replicas.choose(&counts, state.crypto.random.int(u64), state.now.monotonic_ns) orelse return;
        if (!connect.start_slot(state, state.connections.change(index), endpoint, state.replicas.endpoints[endpoint].round)) return;
        counts.held[endpoint] += 1;
        counts.starting[endpoint] += 1;
    }
}

fn has_free_slot(state: *const State) bool {
    if (!state.has_free_session()) return false;
    for (state.sessions()) |*slot| if (slot.role == .replica and slot.is_free()) return true;
    return false;
}

fn count_connections(state: *const State) replica_choice.Counts {
    var counts: replica_choice.Counts = .{};
    for (state.sessions()) |*slot| switch (slot.role) {
        .primary => if (is_with_primary(slot)) {
            counts.has_primary[slot.endpoint] = true;
        },
        .replica => if (!slot.is_free()) {
            counts.held[slot.endpoint] += 1;
            counts.starting[slot.endpoint] += @intFromBool(slot.is_starting());
        },
        .replication => {},
    };
    return counts;
}

fn is_with_primary(slot: *const ConnectionSlot) bool {
    return slot.role == .primary and slot.is_ready and slot.phase == .open;
}

/// Gives the requests for a replica to the primary when no replica works. While the primary does not work either, they
/// wait for the first of both.
pub fn use_primary(state: *State) void {
    if (state.replica_queue.is_empty() or state.config.without_replica == .wait) return;
    if (has_replica(state) or !has_primary(state)) return;
    for (0..state.memory.requests.len) |_| {
        const index = state.replica_queue.pop(state.memory.requests) orelse return;
        state.memory.requests[index].use_primary();
        state.queue.push(state.memory.requests, index);
    }
}

/// The kind of server whose connections the request lacks, or the outermost transaction that it waits in. Null when it has a
/// connection. A request that takes the first of both lacks the primary, unless that one has not failed.
pub fn lacked_server(state: *const State, slot: *const RequestSlot) ?ServerRole {
    const waiting = if (slot.waits_in) |owner| &state.memory.requests[owner] else slot;
    if (!waiting.is_in_queue()) return null;
    if (waiting.server == .primary or state.config.without_replica == .wait or has_primary(state)) return waiting.server;
    return if (state.last_failures.getPtrConst(.primary).found == null) .replica else .primary;
}

/// Whether a replica works, or one can still turn out to work.
fn has_replica(state: *const State) bool {
    if (state.memory.replica_count == 0) return false;
    for (state.sessions()) |*slot| if (slot.has_replica()) return true;
    return !state.replicas.is_exhausted(&count_connections(state));
}

fn has_primary(state: *const State) bool {
    for (state.sessions()) |*slot| if (is_with_primary(slot)) return true;
    return false;
}
