//! How a pool gives requests to its connections, and what it makes of their events (docs/design.md §6, §7 and §9).
const std = @import("std");
const assert = std.debug.assert;
const connection_module = @import("connection");
const core = @import("core");
const connect = @import("pool_connect.zig");
const connection_slot = @import("connection_slot.zig");
const event_module = @import("event.zig");
const limits = @import("limits.zig");
const listen = @import("pool_listen.zig");
const nested = @import("pool_nested.zig");
const pool_log = @import("pool_log.zig");
const position = @import("pool_position.zig");
const replicate = @import("pool_replicate.zig");
const request_slot = @import("request_slot.zig");
const stop = @import("pool_stop.zig");
const ConnectionSlot = connection_slot.ConnectionSlot;
const Event = event_module.Event;
const Index = request_slot.Index;
const RequestSlot = request_slot.RequestSlot;
const State = @import("pool_state.zig").State;
const never = request_slot.never;

const probe: connection_module.Request = .{ .kind = .probe };
const rollback: connection_module.Request = .{ .kind = .rollback, .is_in_transaction = true };

/// Gives each connection what it can take. One that did not change takes only a request of the queue.
pub fn dispatch(state: *State) void {
    if (state.is_closing) return;
    const connections = &state.connections;
    var rest = connections.changed.with(connections.available.in(state.with_requests())).without(state.places.cancelers);
    while (rest.take_first()) |index| {
        serve(state, index);
        // This one took the last request that waited.
        if (state.with_requests().is_empty()) rest = rest.in(connections.changed);
    }
}

fn serve(state: *State, index: u8) void {
    if (!state.connections.get(index).can_work()) return;
    const slot = state.connections.change(index);
    if (slot.needs_rollback or slot.transaction != null or slot.own != .none or state.is_listener(index)) return serve_other(state, index, slot);
    if (slot.is_unused()) give_work(state, index, slot);
}

/// A connection that has a transaction or a request of the pool, or that receives notifications.
noinline fn serve_other(state: *State, index: u8, slot: *ConnectionSlot) void {
    if (slot.needs_rollback) {
        if (slot.connection.is_idle()) submit_own(state, slot, .rollback, &rollback, state.config.cancel_wait_ns);
    } else if (slot.transaction) |owner| {
        serve_transaction(state, index, slot, owner);
    } else if (slot.is_unused()) {
        listen.serve(state, slot);
    } else if (slot.own == .replication) {
        slot.connection.send_confirmed();
    }
}

fn give_work(state: *State, index: u8, slot: *ConnectionSlot) void {
    const now_ns = state.now.monotonic_ns;
    slot.is_retired = slot.is_retired or connect.is_promoted(slot);
    if (slot.is_retired or now_ns >= slot.retire_at_ns) return slot.close(.closed, now_ns);
    const role: event_module.ServerRole = if (slot.role == .replica) .replica else .primary;
    const request = state.queue_of(role).pop(state.memory.requests) orelse return probe_idle(state, slot);
    const next = &state.memory.requests[request];
    next.connection = index;
    if (next.is_transaction() or next.after != null or next.wants_position) return give_ordered(state, index, slot, request);
    next.phase = .sent;
    pool_log.on_sent(state, index, next);
    start_running(slot, &.{request}, false);
    slot.connection.submit(&next.request);
}

/// Gives the connection a transaction, or a request that has to do with the server's position.
noinline fn give_ordered(state: *State, index: u8, slot: *ConnectionSlot, request: Index) void {
    const next = &state.memory.requests[request];
    if (next.is_transaction()) {
        next.transaction.is_queued = false;
        slot.transaction = request;
        return serve_transaction(state, index, slot, request);
    }
    next.phase = .sent;
    pool_log.on_sent(state, index, next);
    start_running(slot, &.{request}, false);
    // Each has a transaction of its own, so the request sees what the server had when it said its position.
    if (next.after != null) slot.connection.submit(&position.request);
    slot.connection.submit(&next.request);
    if (next.wants_position) slot.connection.submit(&position.request);
}

/// Asks the server for an answer when the connection had nothing to do for some time.
pub fn probe_idle(state: *State, slot: *ConnectionSlot) void {
    if (state.now.monotonic_ns < slot.idle_since_ns +| state.config.idle_probe_ns) return;
    submit_own(state, slot, .probe, &probe, state.config.probe_wait_ns);
}

pub fn start_running(slot: *ConnectionSlot, requests: []const Index, is_bundle: bool) void {
    assert(slot.running_count == 0);
    @memcpy(slot.running[0..requests.len], requests);
    slot.running_count = @intCast(requests.len);
    slot.ended_count = 0;
    slot.is_bundle = is_bundle;
    slot.is_behind = false;
}

/// Submits a request of the pool, which must end in `wait_ns`.
pub fn submit_own(state: *State, slot: *ConnectionSlot, own: @FieldType(ConnectionSlot, "own"), request: *const connection_module.Request, wait_ns: u64) void {
    slot.own = own;
    slot.start_wait(state.now.monotonic_ns, wait_ns);
    slot.connection.submit(request);
}

/// Sends the statements that wait, and then the end of the transaction. Statements that arrive while others run
/// wait for those, because the server must run none after one that fails.
fn serve_transaction(state: *State, index: u8, slot: *ConnectionSlot, owner: Index) void {
    const transaction = &state.memory.requests[owner].transaction;
    if (state.memory.requests[owner].after != null) {
        if (slot.connection.is_idle()) position.ask(state, slot);
        return;
    }
    if (slot.running_count == 0) if (transaction.waiting.first) |first| submit_waiting(state, index, slot, owner, &state.memory.requests[first]);
    if (state.memory.requests[owner].phase != .ending or slot.is_end_sent or !transaction.waiting.is_empty()) return;
    // The end cannot go out behind statements of a transaction inside, because one that fails must not end the outer one.
    // Nothing goes out behind a way back.
    if (slot.running_count > 0 and (slot.level != owner or slot.runs_way_back())) return;
    slot.is_end_sent = true;
    state.memory.requests[owner].phase = .sent;
    pool_log.on_sent(state, index, &state.memory.requests[owner]);
    if (transaction.is_spoiled) slot.connection.spoil();
    slot.connection.submit(&state.memory.requests[owner].request);
    if (state.memory.requests[owner].wants_position) slot.connection.submit(&position.request);
}

fn submit_waiting(state: *State, index: u8, slot: *ConnectionSlot, owner: Index, first: *RequestSlot) void {
    if (first.request.kind == .rollback_to) return nested.send_way_back(state, index, slot, first);
    submit_bundle(state, index, slot, owner, first.level);
}

/// The connection has the statement from now on, or the end of a transaction inside another one.
pub fn hand_over(state: *State, index: u8, request: *RequestSlot) void {
    stop.leave_queue(state, request);
    request.phase = .sent;
    request.connection = index;
    pool_log.on_sent(state, index, request);
}

/// The statements share one Sync, and they are all of the transaction at `level`. So when BEGIN or one of them fails,
/// the server runs none of those behind it. A COPY has a Sync of its own, behind its data, so it goes out alone.
fn submit_bundle(state: *State, index: u8, slot: *ConnectionSlot, owner: Index, level: Index) void {
    const transaction = &state.memory.requests[owner].transaction;
    const innermost = &state.memory.requests[level];
    var requests: [connection_module.limits.batch_statements_max]Index = undefined;
    var count: usize = 0;
    var is_copy = false;
    for (&requests, &slot.bundle_parts) |*request, *part| {
        request.* = transaction.waiting.first orelse break;
        const statement = &state.memory.requests[request.*];
        if (count > 0 and (is_copy or statement.request.copy() != null)) break;
        if (statement.level != level or statement.request.kind == .rollback_to) break;
        is_copy = statement.request.copy() != null;
        hand_over(state, index, statement);
        part.* = statement.parts[0];
        count += 1;
    }
    start_running(slot, requests[0..count], !is_copy);
    slot.bundle = .{
        .kind = .statements,
        .is_in_transaction = true,
        .is_bundle = !is_copy,
        .begin = if (transaction.is_begun) null else transaction.begin,
        .savepoints = nested.take_savepoints(state, innermost),
        .parts = slot.bundle_parts[0..count],
    };
    transaction.is_begun = true;
    slot.level = level;
    slot.level_depth = innermost.transaction.depth;
    slot.connection.submit(&slot.bundle);
}

/// Reads what the server sent, up to the next event for the program.
pub fn advance(state: *State, index: u8) void {
    const slot = state.connections.get(index);
    if (can_read(slot) and !slot.connection.is_quiet()) read_events(state, index);
    if (slot.phase == .open and (!slot.has_session or slot.connection.is_closing())) state.connections.change(index).start_closing(state.now.monotonic_ns);
    if (slot.phase == .closed and slot.handshake != null) connect.free_handshake(state, state.connections.change(index));
}

/// The same for each connection that changed since it was read.
pub fn advance_unread(state: *State) void {
    var unread = state.connections.unread;
    while (unread.take_first()) |index| advance(state, index);
}

/// The program takes each event before the next one, and it asks for the rows of a manual flow. A receive can be on its
/// way: it writes behind what the connection reads.
fn can_read(slot: *const ConnectionSlot) bool {
    return slot.has_session and slot.stash == null and slot.paused_by == null;
}

fn read_events(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    // Each event takes a message at least, or it ends a request, a part of one or the connection.
    for (0..slot.input.len + limits.connection_requests_max + 1) |_| {
        const event = slot.connection.next() orelse return;
        on_event(state, index, slot, event);
        if (slot.stash != null or !slot.has_session) return;
    }
    unreachable;
}

fn on_event(state: *State, index: u8, slot: *ConnectionSlot, event: *const connection_module.Event) void {
    switch (event.*) {
        .rows => |*rows| on_rows(state, index, slot, rows),
        .ended => |*ended| on_ended(state, index, slot, ended),
        else => on_rare_event(state, index, slot, event),
    }
}

/// Takes the events that most requests do not have. Its code stays out of the loop that reads the events, which is short
/// then, and fast.
noinline fn on_rare_event(state: *State, index: u8, slot: *ConnectionSlot, event: *const connection_module.Event) void {
    switch (event.*) {
        .rows, .ended => unreachable,
        .started => connect.on_started(state, index),
        .copy_writable => |writer| stash_event(state, index, request_of_copy(slot), .{ .copy_writable = writer }),
        .copy_data => |*reader| on_copy_data(state, index, slot, reader),
        .notification => |*notification| listen.on_notification(state, slot, notification),
        .notice => |*notice| pool_log.on_notice(state, index, notice),
        .replicating => replicate.on_replicating(state, index),
        .slot_made => |made| replicate.on_slot_made(state, index, made),
        .change => |change| replicate.on_change(state, index, change),
        .part_ended => |*ended| on_part_ended(state, index, slot, ended),
        .closed => |*closed| connect.on_closed(state, index, closed),
    }
}

fn on_rows(state: *State, index: u8, slot: *ConnectionSlot, rows: *const connection_module.Rows) void {
    if (slot.connection.oldest().?.reads_position) return position.on_rows(slot, rows);
    const request = slot.running[if (slot.is_bundle) rows.part else 0];
    const running = &state.memory.requests[request];
    pool_log.on_answer(state, running);
    if (running.stop != null or slot.is_behind) {
        running.has_lost_rows = true;
        return;
    }
    const part = if (slot.is_bundle) 0 else rows.part;
    slot.rows = .{
        .part = part,
        .internal = .{
            .statement = switch (running.parts[part].statement) {
                .declared => |statement| &state.memory.statements[statement],
                .dynamic => null,
                .copy => unreachable,
            },
            .rows = &slot.connection.event.rows,
        },
    };
    stash_event(state, index, request, .{ .rows = &slot.rows });
}

/// Keeps an event of a request that goes on until the program takes it.
pub fn stash_event(state: *State, index: u8, request: Index, kind: Event.Kind) void {
    const running = &state.memory.requests[request];
    assert(running.phase == .sent or running.phase == .listening or running.phase == .replicating);
    pool_log.on_answer(state, running);
    state.connections.stash(index, .{ .request = request, .is_final = false, .order = state.next_order(), .event = .{ .handle = @enumFromInt(running.id), .token = running.token, .kind = kind } });
}

/// The COPY that the connection runs. Nothing else runs there.
fn request_of_copy(slot: *const ConnectionSlot) Index {
    assert(slot.running_count == 1 and slot.ended_count == 0);
    return slot.running[0];
}

fn on_copy_data(state: *State, index: u8, slot: *ConnectionSlot, reader: *const connection_module.CopyReader) void {
    const request = request_of_copy(slot);
    if (state.memory.requests[request].stop != null) {
        state.memory.requests[request].has_lost_rows = true;
        return;
    }
    slot.copy_reader = reader.*;
    stash_event(state, index, request, .{ .copy_data = &slot.copy_reader });
}

fn on_part_ended(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection_module.PartEnded) void {
    assert(ended.part == slot.ended_count and ended.part < slot.running_count);
    const request = slot.running[ended.part];
    const running = &state.memory.requests[request];
    slot.ended_count += 1;
    pool_log.on_answer(state, running);
    if (running.is_nested() and slot.transaction != null) nested.on_released(slot, running);
    give_end(state, index, request, if (ended.cause orelse cause_of_lost_rows(running)) |cause|
        .{ .failed = .{ .cause = cause, .outcome = .in_transaction, .server = null, .span = &running.span } }
    else
        .{ .done = .{ .outcome = .in_transaction, .rows_affected = ended.rows, .warning = ended.warning, .span = &running.span } });
}

/// Keeps the final event of a request until the program takes it.
pub fn give_end(state: *State, index: u8, request: Index, kind: Event.Kind) void {
    const ended = &state.memory.requests[request];
    assert(ended.phase == .sent or ended.phase == .replicating);
    ended.phase = .ended;
    pool_log.on_request_ended(state, ended, if (kind == .done) kind.done.rows_affected else 0);
    state.connections.stash(index, .{ .request = request, .is_final = true, .order = state.next_order(), .event = .{ .handle = @enumFromInt(ended.id), .token = ended.token, .kind = kind } });
}

fn on_ended(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    if (slot.running_count > 0 and slot.own == .none and !ended.request.reads_position) {
        end_running(state, index, slot, ended);
    } else {
        end_other(state, index, slot, ended);
    }
    if (slot.running_count > 0) return;
    if (slot.cancel == .wanted) slot.cancel = .none;
    // The end of a transaction can still run, and it can be late itself.
    if (slot.is_end_sent and state.memory.requests[slot.transaction.?].stop != null) return;
    slot.idle_since_ns = state.now.monotonic_ns;
    position.limit_wait(state, slot, slot.stop_at_ns);
    slot.stop_at_ns = never;
}

/// The end of a request of the pool, or of a whole transaction.
noinline fn end_other(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    if (ended.request.reads_position) return position.on_ended(state, index, ended);
    if (slot.own == .none) return end_transaction(state, index, slot, ended);
    const own = slot.own;
    slot.own = .none;
    switch (own) {
        .none => unreachable,
        .probe => {},
        .rollback => slot.needs_rollback = false,
        .command => listen.on_ended(state, slot, ended),
        // It has no end but that of its session.
        .replication => unreachable,
        .session_sql => return connect.on_session_sql_ended(state, index, ended),
    }
    slot.end_wait();
}

/// The end of a request that is no part of a transaction.
fn end_running(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    if (ended.request.kind == .rollback_to) return nested.on_way_back(state, index, slot, ended);
    if (slot.is_bundle or slot.transaction != null) return end_statements(state, index, slot, ended);
    assert(slot.running_count == 1 and slot.ended_count == 0);
    const request = slot.running[0];
    slot.running_count = 0;
    retire_standby(state, slot, ended);
    if (slot.is_behind and position.ask_primary(state, slot, request, ended)) return;
    report_end(state, slot, &state.memory.requests[request], ended);
    give_last(state, index, slot, request, ended);
}

/// The end of a statement of a transaction, or of those that have none of their own.
noinline fn end_statements(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    // Only a request that waits for no transaction asks for the position, so none here can be behind.
    assert(!slot.is_behind);
    const running = slot.running[slot.ended_count..slot.running_count];
    const failed = if (slot.is_bundle) @max(ended.part, slot.ended_count) - slot.ended_count else 0;
    slot.running_count = 0;
    slot.ended_count = 0;
    retire_standby(state, slot, ended);
    if (failed < running.len) report_end(state, slot, &state.memory.requests[running[failed]], ended);
    const others = if (ended.cause != null) nested.retry_end(state, slot, running) else running;
    if (failed < others.len) give_last(state, index, slot, others[failed], ended);
    // A COPY of a transaction is no bundle, but the statements behind it end with it too.
    if (ended.cause != null) end_bundle(state, slot, others, failed, ended);
}

/// The other statements of a bundle end when one of them fails, or the connection.
fn end_bundle(state: *State, slot: *ConnectionSlot, running: []const Index, failed: usize, ended: *const connection_module.Ended) void {
    const is_lost = slot.connection.is_closing();
    const other: core.Cause = if (!is_lost) .transaction_aborted else if (ended.cause.? == .closed) .closed else .connection;
    for (running, 0..) |request, offset| if (offset != failed) {
        state.end_request(request, state.memory.requests[request].stop orelse other, ended.outcome);
    };
    // The end of the connection says more of those that wait.
    if (!is_lost and slot.transaction != null) stop.spoil(state, nested.failed_level(state, slot, ended.begins_left));
}

/// The end of a request comes now, or once the position is there that the program asked for.
fn give_last(state: *State, index: u8, slot: *ConnectionSlot, request: Index, ended: *const connection_module.Ended) void {
    const running = &state.memory.requests[request];
    if (running.wants_position and position.hold(slot, request, &kind_of(running, ended))) return;
    give_end(state, index, request, kind_of(running, ended));
}

fn end_transaction(state: *State, index: u8, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    assert(slot.is_end_sent);
    const owner = slot.transaction.?;
    slot.is_end_sent = false;
    slot.transaction = null;
    end_whole(state, index, slot, owner, ended);
}

/// The end of a transaction, or of one inside another one. When the program abandoned it, nobody learns the end.
pub fn end_whole(state: *State, index: u8, slot: *ConnectionSlot, request: Index, ended: *const connection_module.Ended) void {
    const transaction = &state.memory.requests[request];
    report_end(state, slot, transaction, ended);
    if (!transaction.transaction.is_silent) return give_last(state, index, slot, request, ended);
    transaction.phase = .ended;
    state.free(request);
}

/// The end is an answer of the server, unless the connection made it because it closed.
fn report_end(state: *State, slot: *const ConnectionSlot, request: *RequestSlot, ended: *const connection_module.Ended) void {
    if (!slot.connection.is_closing() or ended.server != null) pool_log.on_answer(state, request);
}

fn kind_of(request: *const RequestSlot, ended: *const connection_module.Ended) Event.Kind {
    const cause = ended.cause orelse cause_of_lost_rows(request) orelse
        return .{ .done = .{ .outcome = ended.outcome, .rows_affected = ended.rows, .warning = ended.warning, .span = &request.span } };
    return .{ .failed = .{ .cause = cause_of(request, cause, ended), .outcome = ended.outcome, .server = ended.server, .span = &request.span } };
}

/// The server ended the request before the pool could stop it, but the program does not have all rows. When the pool did not
/// stop it, a replica was behind, and it became a primary before the end: another server cannot run the request again.
fn cause_of_lost_rows(request: *const RequestSlot) ?core.Cause {
    return if (request.has_lost_rows) request.stop orelse .connection else null;
}

/// A request that the pool stopped fails for that reason, unless the server had another one.
fn cause_of(request: *const RequestSlot, cause: core.Cause, ended: *const connection_module.Ended) core.Cause {
    const reason = request.stop orelse return if (cause == .deadline) .connection else cause;
    return switch (cause) {
        .server => if (ended.server.?.sqlstate == .query_canceled) reason else cause,
        .connection, .deadline, .transaction_aborted => reason,
        .canceled, .type_mismatch, .row_too_large, .transaction_left_open, .copy, .protocol, .closed => cause,
        // They end a replication, and never a request.
        .unlisted_table, .no_publication, .unlimited_log, .slot_lost => unreachable,
    };
}

/// A primary that became a standby refuses each write. The pool then looks for the new primary.
pub fn retire_standby(state: *State, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    const server = ended.server orelse return;
    if (server.sqlstate != .read_only_sql_transaction or state.config.require != .primary or slot.role != .primary) return;
    if (slot.transaction) |owner| if (state.memory.requests[owner].transaction.is_read_only) return;
    slot.is_retired = true;
}
