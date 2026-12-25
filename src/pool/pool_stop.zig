//! How a pool ends a request before its time: a cancel, a deadline, or the end of the pool (docs/design.md §8).
const assert = @import("std").debug.assert;
const core = @import("core");
const connect = @import("pool_connect.zig");
const listen = @import("pool_listen.zig");
const nested = @import("pool_nested.zig");
const replica = @import("pool_replica.zig");
const replicate = @import("pool_replicate.zig");
const request_slot = @import("request_slot.zig");
const submit = @import("pool_submit.zig");
const ConnectionSlot = @import("connection_slot.zig").ConnectionSlot;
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
    // A request that stops can get another deadline, which counts too.
    state.deadline_ns = never;
    for (state.memory.requests, 0..) |*slot, index| {
        if (!is_timed(slot)) continue;
        if (slot.deadline_ns <= state.now.monotonic_ns) {
            stop_request(state, @intCast(index), .deadline);
        } else {
            state.deadline_ns = @min(state.deadline_ns, slot.deadline_ns);
        }
    }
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
    slot.lacked_server = replica.lacked_server(state, slot);
    switch (slot.phase) {
        .free, .ended => unreachable,
        // A request that has its stop waits for the server's answer, or for its UNLISTEN.
        .queued => if (slot.stop == null) stop_queued(state, slot, cause),
        .sent => if (slot.stop == null) stop_sent(state, slot, cause),
        .listening => {
            listen.stop(state, index, cause);
            drop_rows(state, state.memory.listener.?);
        },
        .replicating => replicate.stop(state, index, cause),
        .open, .ending => {
            if (slot.is_nested()) return nested.stop_end(state, slot, cause);
            if (slot.connection) |connection| stop_running(state, connection, cause);
            lose_transaction(state, slot, cause);
        },
    }
}

fn stop_queued(state: *State, slot: *RequestSlot, cause: core.Cause) void {
    const transaction = if (slot.waits_in != null) &state.memory.requests[slot.level] else null;
    leave_queue(state, slot);
    state.end_request(RequestSlot.index_of(slot.id), cause, .not_committed);
    if (transaction) |found| spoil(state, found);
}

fn stop_sent(state: *State, slot: *RequestSlot, cause: core.Cause) void {
    mark(state, slot, cause);
    const connection = slot.connection.?;
    // What ends a statement of a transaction, or its end, ends the statements that run with it.
    if (state.connections.get(connection).transaction != null) stop_running(state, connection, cause);
    stop_connection(state, connection);
}

/// Takes the slot out of the list that it waits in.
pub fn leave_queue(state: *State, slot: *RequestSlot) void {
    const others = if (slot.channel == null) state.queue_of(slot.server) else &state.commands;
    const list = if (slot.waits_in) |owner| &state.memory.requests[owner].transaction.waiting else others;
    list.remove(state.memory.requests, RequestSlot.index_of(slot.id));
    slot.waits_in = null;
    slot.transaction.is_queued = false;
}

/// Ends each statement of the transaction that no connection has, and the end of each transaction inside it. Its own end
/// stays.
pub fn end_waiting(state: *State, transaction: *RequestSlot, cause: core.Cause) void {
    nested.take_over(state, transaction);
    var next = nested.root_of(state, transaction).transaction.waiting.first;
    for (0..state.memory.requests.len) |_| {
        const index = next orelse return;
        const slot = &state.memory.requests[index];
        next = slot.next;
        if (slot == transaction or !nested.is_inside(state, slot.level, transaction)) continue;
        slot.lacked_server = replica.lacked_server(state, slot);
        leave_queue(state, slot);
        // What a rollback asks for is so.
        const is_rollback = slot.is_nested() and !slot.transaction.is_kept;
        state.end_request(index, if (is_rollback) null else slot.stop orelse cause, .not_committed);
    }
    assert(next == null);
}

/// A statement of the transaction failed or never ran. So no other one may run, and none may commit. The transactions
/// around it go on.
pub fn spoil(state: *State, transaction: *RequestSlot) void {
    // An abandoned slot is free once it ends.
    const root = nested.root_of(state, transaction);
    transaction.transaction.is_spoiled = true;
    end_waiting(state, transaction, .transaction_aborted);
    if (transaction != root) nested.spoil(state, transaction);
    settle(state, root);
}

/// An outer transaction lost statements that waited, so its end can go out now. It can have nothing left for a connection.
pub fn settle(state: *State, root: *RequestSlot) void {
    if (root.phase == .ending and submit.is_unheard(root)) return submit.end_unheard(state, root);
    if (root.connection) |index| _ = state.connections.change(index);
    if (root.transaction.is_queued and root.transaction.waiting.is_empty()) leave_queue(state, root);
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

/// A cancel can still come to the server after the request that it was for. So the connection takes no other request, and the
/// transactions around the one that was stopped cannot go on.
pub fn retire_canceled(state: *State, slot: *ConnectionSlot) void {
    slot.is_retired = true;
    const owner = &state.memory.requests[slot.transaction orelse return];
    if (owner.phase != .sent and !owner.transaction.is_spoiled) lose_transaction(state, owner, .connection);
}

/// Keeps why a request was stopped. The end of a transaction inside another one still waits for its statements and for the
/// way back, and each of the two has `cancel_wait_ns`.
pub fn mark(state: *State, slot: *RequestSlot, cause: core.Cause) void {
    if (slot.stop != null) return;
    slot.stop = cause;
    if (!slot.is_nested()) return;
    slot.deadline_ns = state.now.monotonic_ns +| state.config.cancel_wait_ns +| state.config.cancel_wait_ns;
    state.deadline_ns = @min(state.deadline_ns, slot.deadline_ns);
}

pub fn stop_running(state: *State, index: u8, cause: core.Cause) void {
    const slot = state.connections.change(index);
    if (slot.running_count == 0) return;
    for (slot.running[slot.ended_count..slot.running_count]) |request| mark(state, &state.memory.requests[request], cause);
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
    if (slot.cancel == .none and slot.running_count > 0 and !slot.runs_way_back() and slot.connection.cancel_key() != null) slot.cancel = .wanted;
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
        // The outer transaction ends what waits of one inside it.
        .open, .ending => if (!slot.is_nested()) lose_transaction(state, slot, .closed),
        .replicating => replicate.stop(state, @intCast(index), .closed),
        .queued => if (slot.waits_in == null) {
            leave_queue(state, slot);
            state.end_request(@intCast(index), .closed, .not_committed);
        },
    };
}
