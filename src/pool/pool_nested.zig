//! How a pool runs the transactions inside a transaction (docs/design.md §7, "Nested transactions"). Each one is a
//! savepoint of the server. The outer transaction has the connection, and its list has the statements of them all in
//! the order in which the program gave them. `spec/tla/nested_transactions` is the model of these rules.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const core = @import("core");
const event = @import("event.zig");
const limits = @import("limits.zig");
const request_slot = @import("request_slot.zig");
const stop = @import("pool_stop.zig");
const submit = @import("pool_submit.zig");
const work = @import("pool_work.zig");
const ConnectionSlot = @import("connection_slot.zig").ConnectionSlot;
const Index = request_slot.Index;
const RequestSlot = request_slot.RequestSlot;
const State = @import("pool_state.zig").State;

/// The commands of the savepoint at one depth. The outer transaction has the depth zero, and no savepoint.
const depths: usize = limits.nested_transactions_max + 1;
const savepoints = texts("SAVEPOINT trompa_{d}");
const releases = texts("RELEASE SAVEPOINT trompa_{d}");
/// The savepoint stays after the way back to it, so it is released too.
const ways_back = texts("ROLLBACK TO SAVEPOINT trompa_{0d};RELEASE SAVEPOINT trompa_{0d}");

fn texts(comptime format: []const u8) [depths][]const u8 {
    var list: [depths][]const u8 = undefined;
    for (&list, 0..) |*text, depth| text.* = std.fmt.comptimePrint(format, .{depth});
    return list;
}

/// Reserves the slot of a transaction inside another one. The server learns of it with its first statement.
pub fn begin(state: *State, around: event.Transaction, now_ns: u64) event.SubmitError!event.Transaction {
    const slot = try submit.claim(state, now_ns);
    const parent = try submit.find_innermost(state, around);
    if (parent.transaction.depth == limits.nested_transactions_max) return error.NestedTooDeep;
    slot.transaction = .{ .parent = RequestSlot.index_of(parent.id), .depth = parent.transaction.depth + 1 };
    parent.transaction.child = submit.use(state, slot, &.{ .deadline_ns = request_slot.never });
    slot.phase = .open;
    return @enumFromInt(slot.id);
}

/// The transaction that has the connection and the list.
pub fn root_of(state: *const State, slot: *RequestSlot) *RequestSlot {
    return ancestor_of(state, slot, 0);
}

/// The transaction at `depth` that is around this one, or this one.
fn ancestor_of(state: *const State, slot: *RequestSlot, depth: usize) *RequestSlot {
    assert(depth <= slot.transaction.depth);
    var found = slot;
    for (depth..slot.transaction.depth) |_| found = &state.memory.requests[found.transaction.parent.?];
    return found;
}

/// Whether the transaction at `index` is `around`, or inside it.
pub fn is_inside(state: *const State, index: Index, around: *RequestSlot) bool {
    const slot = &state.memory.requests[index];
    if (slot.transaction.depth < around.transaction.depth) return false;
    return ancestor_of(state, slot, around.transaction.depth) == around;
}

/// Why the slot cannot run in the transaction, or null. It lacks the same server as the transaction.
pub fn share_loss(state: *const State, slot: *RequestSlot, transaction: *const RequestSlot) ?core.Cause {
    var found = transaction;
    for (0..depths) |_| {
        if (found.transaction.loss) |cause| {
            slot.lacked_server = found.lacked_server;
            return cause;
        }
        if (found.transaction.is_spoiled) return .transaction_aborted;
        found = &state.memory.requests[found.transaction.parent orelse return null];
    }
    unreachable;
}

/// Ends the transactions inside that the program has not ended. It learns nothing of them.
pub fn drop_open(state: *State, slot: *RequestSlot) void {
    var next = slot.transaction.child;
    slot.transaction.child = null;
    for (0..depths) |_| {
        const index = next orelse return;
        const inner = &state.memory.requests[index];
        assert(inner.phase == .open);
        next = inner.transaction.child;
        inner.phase = .ended;
        state.free(index);
    }
    unreachable;
}

/// What the connection runs of a transaction inside this one counts for this one from now on. The one inside can end before
/// it, and this one is undone whole.
pub fn take_over(state: *State, slot: *RequestSlot) void {
    const connection_index = running_connection(state, slot) orelse return;
    state.connections.change(connection_index).level = RequestSlot.index_of(slot.id);
}

/// The connection that runs statements of the transaction, or of one inside it.
fn running_connection(state: *const State, slot: *RequestSlot) ?u8 {
    const index = root_of(state, slot).connection orelse return null;
    const found = state.connections.get(index);
    return if (found.running_count > 0 and is_inside(state, found.level, slot)) index else null;
}

/// Ends a transaction inside another one, whose program gives it no more statements. Its slot has the options of the end.
pub fn end(state: *State, slot: *RequestSlot, kind: submit.TransactionEnd) void {
    const index = RequestSlot.index_of(slot.id);
    const parent = &state.memory.requests[slot.transaction.parent.?];
    const root = root_of(state, slot);
    parent.transaction.child = null;
    slot.transaction.is_kept = kind == .commit;
    slot.level = index;
    if (kind == .rollback or slot.transaction.is_spoiled) {
        turn_back(slot);
    } else {
        slot.parts[0] = .{ .statement = .{ .dynamic = .{ .sql = releases[slot.transaction.depth], .type_ids = &.{} } } };
        submit.set_statements(slot, 1);
    }
    if (share_loss(state, slot, parent)) |cause| return state.end_request(index, if (kind == .commit) cause else null, .not_committed);
    if (!slot.transaction.is_begun and !has_waiting(state, root, slot)) {
        end_unsent(state, slot);
        return stop.settle(state, root);
    }
    state.deadline_ns = @min(state.deadline_ns, slot.deadline_ns);
    slot.waits_in = RequestSlot.index_of(root.id);
    root.transaction.waiting.push(state.memory.requests, index);
    if (root.connection) |found| _ = state.connections.change(found) else assert(root.transaction.is_queued);
}

/// Whether a statement of the transaction, or of one inside it, waits. The program ends the innermost transaction that is
/// open, so its statements are the last ones.
fn has_waiting(state: *const State, root: *const RequestSlot, slot: *RequestSlot) bool {
    const last = root.transaction.waiting.last orelse return false;
    return is_inside(state, state.memory.requests[last].level, slot);
}

/// Ends a transaction that the server never learned of, or whose savepoint it does not have.
fn end_unsent(state: *State, slot: *RequestSlot) void {
    const is_kept = slot.transaction.is_kept and !slot.transaction.is_spoiled;
    state.end_request(RequestSlot.index_of(slot.id), cause_of_end(slot), if (is_kept) .in_transaction else .not_committed);
}

/// Why the end of the transaction is not what the program asked for, or null.
fn cause_of_end(slot: *const RequestSlot) ?core.Cause {
    if (!slot.transaction.is_kept or !slot.transaction.is_spoiled) return null;
    return slot.stop orelse .transaction_aborted;
}

/// A statement of the transaction failed or never ran, so the server goes back to the savepoint, or the program learns that
/// it never came there. The transactions around it go on.
pub fn spoil(state: *State, slot: *RequestSlot) void {
    assert(slot.is_nested() and slot.transaction.is_spoiled);
    if (slot.waits_in == null) return;
    assert(slot.phase == .ending);
    turn_back(slot);
    if (slot.transaction.is_begun) return;
    stop.leave_queue(state, slot);
    end_unsent(state, slot);
}

fn turn_back(slot: *RequestSlot) void {
    slot.request = .{ .kind = .rollback_to, .is_in_transaction = true, .script = ways_back[slot.transaction.depth] };
}

/// The program, or the time, ends the wait for the end of a transaction. It then goes back to its savepoint.
pub fn stop_end(state: *State, slot: *RequestSlot, cause: core.Cause) void {
    assert(slot.phase == .ending and slot.waits_in != null);
    if (slot.stop != null) {
        // The way back is late, so nothing says that the connection can still go on.
        if (slot.deadline_ns <= state.now.monotonic_ns) stop.lose_transaction(state, root_of(state, slot), .connection);
        return;
    }
    stop.mark(state, slot, cause);
    if (running_connection(state, slot)) |index| stop.stop_running(state, index, cause);
    stop.spoil(state, slot);
}

/// The savepoints that the statements of the transaction need first, the outer one first. The connection has them after
/// this.
pub fn take_savepoints(state: *State, slot: *RequestSlot) []const []const u8 {
    const last = slot.transaction.depth;
    var first: usize = last + 1;
    var found = slot;
    for (0..last) |_| {
        if (found.transaction.is_begun) break;
        found.transaction.is_begun = true;
        first = found.transaction.depth;
        found = &state.memory.requests[found.transaction.parent.?];
    }
    return savepoints[first .. last + 1];
}

/// Sends the way back to a savepoint. It goes out alone, because the server refuses all else until it is done.
pub fn send_way_back(state: *State, index: u8, slot: *ConnectionSlot, transaction: *RequestSlot) void {
    assert(transaction.transaction.is_begun);
    const request = RequestSlot.index_of(transaction.id);
    work.hand_over(state, index, transaction);
    work.start_running(slot, &.{request}, false);
    slot.level = request;
    // It was stopped while a statement ran.
    if (transaction.stop != null) slot.stop_at_ns = transaction.deadline_ns;
    slot.connection.submit(&transaction.request);
}

/// Few requests end here, so the loop that reads the events stays short.
pub noinline fn on_way_back(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection.Ended) void {
    const request = slot.running[0];
    const transaction = &state.memory.requests[request];
    assert(!transaction.transaction.is_kept or transaction.transaction.is_spoiled);
    slot.running_count = 0;
    var last = ended.*;
    if (!slot.connection.is_closing()) {
        // Without the way back, the server takes nothing but the rollback of the whole transaction.
        if (ended.cause != null) if (slot.transaction) |owner| stop.spoil(state, &state.memory.requests[owner]);
        last.cause = cause_of_end(transaction);
    }
    work.end_whole(state, index, slot, request, &last);
}

/// The server released the savepoint. What still comes for the statements counts for the transaction around it.
pub fn on_released(slot: *ConnectionSlot, released: *const RequestSlot) void {
    if (slot.level == RequestSlot.index_of(released.id)) slot.level = released.transaction.parent.?;
}

/// The last statement of a bundle that failed can be the RELEASE, which did not run. The connection must still go back, so
/// it goes out again before all others, as the way back. It need not when a transaction around this one is undone. Returns
/// the requests that end with the bundle.
pub fn retry_end(state: *State, slot: *const ConnectionSlot, running: []const Index) []const Index {
    const owner = slot.transaction orelse return running;
    if (running.len == 0 or slot.connection.is_closing()) return running;
    const others = running[0 .. running.len - 1];
    const last = running[others.len];
    const transaction = &state.memory.requests[last];
    if (!transaction.is_nested() or slot.level != last) return running;
    transaction.phase = .ending;
    transaction.connection = null;
    transaction.waits_in = owner;
    turn_back(transaction);
    state.memory.requests[owner].transaction.waiting.push_first(state.memory.requests, last);
    return others;
}

/// The transaction that ends with the statements that failed. When a savepoint before them failed, it is the one around
/// that savepoint.
pub fn failed_level(state: *const State, slot: *const ConnectionSlot, begins_left: u8) *RequestSlot {
    const level = &state.memory.requests[slot.level];
    return ancestor_of(state, level, @min(level.transaction.depth, slot.level_depth -| begins_left));
}
