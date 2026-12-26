//! How a pool asks a server for its place in the log, and what follows from the answer (docs/design.md §9, "Reads after a
//! write").
const std = @import("std");
const assert = std.debug.assert;
const connection_module = @import("connection");
const core = @import("core");
const connection_slot = @import("connection_slot.zig");
const event_module = @import("event.zig");
const request_slot = @import("request_slot.zig");
const submit = @import("pool_submit.zig");
const work = @import("pool_work.zig");
const ConnectionSlot = connection_slot.ConnectionSlot;
const Index = request_slot.Index;
const State = @import("pool_state.zig").State;
const never = request_slot.never;

/// A replica says how much of the log it has applied. A primary says where its next change goes, which is behind each
/// commit that a client knows of, also when `synchronous_commit` is off. PostgreSQL's documentation has these functions in
/// "Recovery Control Functions" and "Backup Control Functions".
const sql = "SELECT (CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_insert_lsn() END - '0/0'::pg_lsn)::int8";

pub const request: connection_module.Request = .{
    .kind = .statements,
    .reads_position = true,
    .parts = &.{.{ .statement = .{ .dynamic = .{ .sql = sql, .type_ids = &.{} } } }},
};

/// Asks for the position alone, before a transaction starts.
pub fn ask(state: *State, slot: *ConnectionSlot) void {
    slot.connection.submit(&request);
    limit_wait(state, slot, never);
}

/// A program waits for this, or nobody does. The server gets the time of a probe, and no more than a request had that was
/// stopped: its end comes no later than without the position.
pub fn limit_wait(state: *State, slot: *ConnectionSlot, stop_at_ns: u64) void {
    const next = slot.connection.oldest() orelse return;
    if (!next.reads_position or slot.running_count > 0) return;
    const now_ns = state.now.monotonic_ns;
    slot.start_wait(now_ns, @min(state.config.probe_wait_ns, stop_at_ns -| now_ns));
}

pub fn on_rows(slot: *ConnectionSlot, rows: *const connection_module.Rows) void {
    var left = rows.*;
    const row = left.next() orelse return;
    var columns = row.columns();
    if (row.column_count != 1) return;
    // A server that has applied nothing says NULL.
    const bytes = columns.take() orelse return;
    if (bytes.len != @sizeOf(u64)) return;
    slot.position = @enumFromInt(std.mem.readInt(u64, bytes[0..@sizeOf(u64)], .big));
}

/// The server told its position, or it did not. That counts for the request that runs, for one that is done, or for the
/// transaction that waits to start.
pub fn on_ended(state: *State, index: u8, ended: *const connection_module.Ended) void {
    const slot = state.connections.change(index);
    const position = if (ended.cause == null) slot.position else null;
    slot.position = null;
    slot.end_wait();
    if (slot.held) |held| {
        slot.held = null;
        return give_done(state, index, &held, position);
    }
    if (slot.running_count > 0) {
        slot.is_behind = !has_changes(position, state.memory.requests[slot.running[0]].after.?);
    } else if (slot.transaction) |owner| {
        start_transaction(state, slot, owner, position);
    }
}

fn has_changes(position: ?core.Position, after: core.Position) bool {
    const found = position orelse return false;
    return found.includes(after);
}

fn give_done(state: *State, index: u8, held: *const connection_slot.Held, position: ?core.Position) void {
    const done = &state.memory.requests[held.request];
    work.give_end(state, index, held.request, .{ .done = .{ .outcome = held.outcome, .rows_affected = held.rows_affected, .warning = null, .position = position, .span = &done.span } });
}

/// Keeps the end of a request until the position comes that the connection asked for behind it. False when the program gets
/// the end now.
pub fn hold(slot: *ConnectionSlot, index: Index, kind: *const event_module.Event.Kind) bool {
    assert(slot.held == null);
    const next = slot.connection.oldest() orelse return false;
    if (!next.reads_position or kind.* != .done or kind.done.warning != null) return false;
    slot.held = .{ .request = index, .outcome = kind.done.outcome, .rows_affected = kind.done.rows_affected };
    return true;
}

/// The transaction starts when the replica has what it must see. If not, the primary runs it. The server has not learned of it.
fn start_transaction(state: *State, slot: *ConnectionSlot, index: Index, position: ?core.Position) void {
    const owner = &state.memory.requests[index];
    const after = owner.after orelse return;
    assert(!owner.transaction.is_begun);
    if (!owner.transaction.waiting.is_empty() and has_changes(position, after)) {
        owner.after = null;
        return;
    }
    slot.transaction = null;
    owner.connection = null;
    if (owner.transaction.waiting.is_empty()) {
        if (owner.phase == .ending) submit.end_unsent(state, owner);
        return;
    }
    owner.use_primary();
    owner.transaction.is_queued = true;
    state.queue.push_first(state.memory.requests, index);
}

/// Gives a request to the primary that a replica answered without what the request must see. The program has received nothing
/// of it, and a standby changes nothing, so it can run again. False when that is not so, or when the program stopped it.
pub fn ask_primary(state: *State, slot: *const ConnectionSlot, index: Index, ended: *const connection_module.Ended) bool {
    const running = &state.memory.requests[index];
    if (slot.connection.is_closing() or running.stop != null or !slot.connection.settings.is_standby) return false;
    // The request writes, and a program must not depend on who answers it.
    if (ended.server) |server| if (server.sqlstate == .read_only_sql_transaction) return false;
    running.use_primary();
    running.phase = .queued;
    running.connection = null;
    running.has_lost_rows = false;
    running.span = .{ .submitted_ns = running.span.submitted_ns };
    state.queue.push_first(state.memory.requests, index);
    return true;
}
