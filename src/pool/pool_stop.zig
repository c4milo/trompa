//! How a pool ends a request before its time: a cancel, a deadline, or the end of the pool (docs/design.md §8).
const assert = @import("std").debug.assert;
const core = @import("core");
const connect = @import("pool_connect.zig");
const listen = @import("pool_listen.zig");
const replicate = @import("pool_replicate.zig");
const request_slot = @import("request_slot.zig");
const Index = request_slot.Index;
const RequestSlot = request_slot.RequestSlot;
const State = @import("pool_state.zig").State;
const never = request_slot.never;

/// Ends each wait whose time has come.
pub fn expire(state: *State) void {
    const now_ns = state.now.monotonic_ns;
    if (now_ns >= state.deadline_ns) expire_requests(state);
    state.connections.change_due(now_ns);
    var changed = state.connections.changed;
    while (changed.take_first()) |index| {
        if (now_ns < state.connections.get(index).first_end_ns()) continue;
        const slot = state.connections.change(index);
        if (now_ns >= slot.stop_at_ns) {
            slot.stop_at_ns = never;
            if (slot.phase == .open) slot.close(.deadline, now_ns);
        }
        if (now_ns >= slot.limit_ns) connect.on_limit(state, index);
    }
}

fn expire_requests(state: *State) void {
    var least = never;
    for (state.memory.requests, 0..) |*slot, index| {
        if (!is_timed(slot)) continue;
        if (slot.deadline_ns <= state.now.monotonic_ns) {
            stop_request(state, @intCast(index), .deadline);
        } else {
            least = @min(least, slot.deadline_ns);
        }
    }
    state.deadline_ns = least;
}

/// Whether the deadline of the slot still ends something.
fn is_timed(slot: *const RequestSlot) bool {
    return switch (slot.phase) {
        .free, .ended => false,
        .queued, .sent, .ending, .listening, .replicating => true,
        .open => slot.transaction.loss == null,
    };
}

/// Ends a request. When a connection has it, the server ends it, or the connection closes.
pub fn stop_request(state: *State, index: Index, cause: core.Cause) void {
    const slot = &state.memory.requests[index];
    switch (slot.phase) {
        .free, .ended => unreachable,
        .queued => {
            // It waits for its UNLISTEN.
            if (slot.stop != null) return;
            const owner = slot.waits_in;
            leave_queue(state, slot);
            state.end_request(index, cause, .not_committed);
            if (owner) |owner_index| spoil(state, &state.memory.requests[owner_index]);
        },
        .sent => if (slot.stop == null) {
            slot.stop = cause;
            const connection = slot.connection.?;
            // What ends a statement of a transaction, or its end, ends the statements that run with it.
            if (state.connections.get(connection).transaction != null) stop_running(state, connection, cause);
            stop_connection(state, connection);
        },
        .listening => {
            listen.stop(state, index, cause);
            drop_rows(state, state.memory.listener.?);
        },
        .replicating => replicate.stop(state, index, cause),
        .open, .ending => {
            if (slot.connection) |connection| stop_running(state, connection, cause);
            lose_transaction(state, slot, cause);
        },
    }
}

/// Takes the slot out of the list that it waits in.
pub fn leave_queue(state: *State, slot: *RequestSlot) void {
    const others = if (slot.channel == null) state.queue_of(slot.server) else &state.commands;
    const list = if (slot.waits_in) |owner| &state.memory.requests[owner].transaction.waiting else others;
    list.remove(state.memory.requests, RequestSlot.index_of(slot.id));
    slot.waits_in = null;
    slot.transaction.is_queued = false;
}

/// Ends each statement of the transaction that no connection has.
pub fn end_waiting(state: *State, owner: *RequestSlot, cause: core.Cause) void {
    for (0..state.memory.requests.len) |_| {
        const index = owner.transaction.waiting.first orelse return;
        leave_queue(state, &state.memory.requests[index]);
        state.end_request(index, cause, .not_committed);
    }
    assert(owner.transaction.waiting.is_empty());
}

/// A statement of the transaction failed or never ran. So no other one may run, and none may commit.
pub fn spoil(state: *State, owner: *RequestSlot) void {
    owner.transaction.is_spoiled = true;
    end_waiting(state, owner, .transaction_aborted);
    if (owner.connection) |index| {
        // Its end can go out now.
        _ = state.connections.change(index);
        return;
    }
    if (owner.transaction.is_queued) leave_queue(state, owner);
    if (owner.phase == .ending) state.end_request(RequestSlot.index_of(owner.id), .transaction_aborted, .not_committed);
}

/// The transaction is over, and the program has not ended it. What the program asks of it from now on fails with
/// the same cause. Its connection rolls back.
pub fn lose_transaction(state: *State, owner: *RequestSlot, cause: core.Cause) void {
    assert(owner.is_transaction());
    owner.transaction.loss = cause;
    end_waiting(state, owner, cause);
    if (owner.transaction.is_queued) leave_queue(state, owner);
    if (owner.connection) |index| {
        const connection = state.connections.change(index);
        connection.transaction = null;
        // The server can still hear nothing of the transaction, while a replica says where it is.
        connection.owes_rollback = owner.transaction.is_begun;
        owner.connection = null;
    }
    if (owner.phase == .ending) state.end_request(RequestSlot.index_of(owner.id), cause, .not_committed);
}

fn stop_running(state: *State, index: u8, cause: core.Cause) void {
    const slot = state.connections.change(index);
    if (slot.running_count == 0) return;
    for (slot.running[slot.ended_count..slot.running_count]) |request| {
        const running = &state.memory.requests[request];
        if (running.stop == null) running.stop = cause;
    }
    stop_connection(state, index);
}

/// Asks the server to end what the connection runs, and gives it a time for that. When only a COMMIT is left, there is
/// no cancel: that could end only its wait for a standby.
fn stop_connection(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    if (slot.stop_at_ns == never) slot.stop_at_ns = state.now.monotonic_ns +| state.config.cancel_wait_ns;
    // The server sees a cancel only once more data has come, and it sees the refusal only once it asks for the data.
    if (slot.running_count > 0) slot.connection.refuse_data();
    drop_rows(state, index);
    if (slot.cancel == .none and slot.running_count > 0 and slot.connection.cancel_key() != null) slot.cancel = .wanted;
}

/// The program gets no more events of a request that it stopped, but for the final one.
pub fn drop_rows(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    if (slot.paused_by) |request| if (state.memory.requests[request].stop != null) {
        slot.paused_by = null;
    };
    const stash = slot.stash orelse return;
    const is_taken = state.taken == .connection and state.taken.connection == index;
    if (is_taken or stash.is_final or state.memory.requests[stash.request].stop == null) return;
    state.memory.requests[stash.request].has_lost_rows = true;
    state.connections.drop_stash(index);
}

/// Ends each request that no connection has. The connections end the others when they close.
pub fn end_all(state: *State) void {
    for (state.memory.requests, 0..) |*slot, index| switch (slot.phase) {
        .free, .ended, .sent, .listening => {},
        .open, .ending => lose_transaction(state, slot, .closed),
        .replicating => replicate.stop(state, @intCast(index), .closed),
        .queued => if (slot.waits_in == null) {
            leave_queue(state, slot);
            state.end_request(@intCast(index), .closed, .not_committed);
        },
    };
}
