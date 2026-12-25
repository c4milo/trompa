//! What a pool writes to its log, and the times that it keeps of each request (docs/design.md §4, "Logs and traces").
const std = @import("std");
const assert = std.debug.assert;
const connection_module = @import("connection");
const connection_slot = @import("connection_slot.zig");
const event = @import("event.zig");
const log = @import("log.zig");
const request_slot = @import("request_slot.zig");
const ConnectCause = connection_slot.ConnectCause;
const ConnectionSlot = connection_slot.ConnectionSlot;
const Kind = log.LogEntry.Kind;
const RequestSlot = request_slot.RequestSlot;
const ServerText = log.LogEntry.ServerText;
const State = @import("pool_state.zig").State;

fn add(state: *State, index: u8, kind: Kind, server: ?ServerText) void {
    const slot = state.connections.get(index);
    state.log.add(&.{
        .at_ns = state.now.monotonic_ns,
        .connection = index,
        .endpoint = slot.endpoint,
        .process_id = process_of(slot),
        .kind = kind,
        .server = server,
    });
}

/// The process of the server that has the session. The key for a cancel names it.
fn process_of(slot: *const ConnectionSlot) ?u32 {
    const key = slot.connection.cancel_key() orelse return null;
    return key.process_id;
}

fn text_of(server: ?*const connection_module.ServerError) ?ServerText {
    const found = server orelse return null;
    return .init(found.sqlstate, found.message);
}

pub fn on_opened(state: *State, index: u8) void {
    const took_ns = state.now.monotonic_ns - state.connections.get(index).started_ns;
    add(state, index, .{ .opened = .{ .took_ns = took_ns } }, null);
}

pub fn on_start_failed(state: *State, index: u8, cause: ConnectCause, closed: ?*const connection_module.Closed) void {
    add(state, index, .{ .start_failed = .{
        .cause = cause,
        .tls = if (closed) |end| end.tls else null,
        .retry_wait_ns = retry_wait(state, state.connections.get(index)),
    } }, if (closed) |end| text_of(end.server) else null);
}

pub fn on_ended(state: *State, index: u8, closed: *const connection_module.Closed) void {
    const slot = state.connections.get(index);
    add(state, index, .{ .ended = .{ .cause = end_cause(state, slot, closed.cause), .retry_wait_ns = retry_wait(state, slot) } }, text_of(closed.server));
}

/// How long the pool waits before its next try of this kind.
fn retry_wait(state: *const State, slot: *const ConnectionSlot) u64 {
    const retry_at_ns = switch (slot.role) {
        .primary => state.reconnect.retry_at_ns,
        .replica => state.replicas.endpoints[slot.endpoint].retry_at_ns,
        .replication => state.replicator.reconnect.retry_at_ns,
    };
    return retry_at_ns -| state.now.monotonic_ns;
}

fn end_cause(state: *const State, slot: *const ConnectionSlot, cause: connection_module.CloseCause) log.EndCause {
    return switch (cause) {
        .ended => .lost,
        .server => .server,
        .protocol => .protocol,
        .tls => .tls,
        .encoding, .unusable => .unusable,
        .deadline => if (slot.is_probe_lost) .no_answer else .timeout,
        .closed => if (state.is_closing or slot.role == .replication) .closed else if (slot.is_retired) .retired else .age,
        // They end a session before it starts.
        .authentication, .version, .tls_refused => unreachable,
    };
}

/// The connection that carries a cancel is over. The entry is about the one whose request it cancels.
pub fn on_cancel_over(state: *State, index: u8, cause: ConnectCause) void {
    const canceler = state.connections.get(index);
    assert(canceler.is_canceler);
    const target = canceler.cancels orelse return;
    // The server gives no answer to a cancel. It ends the stream.
    const is_sent = canceler.connection.has_asked and canceler.is_cancel_over;
    add(state, target, if (is_sent) .cancel_sent else .{ .cancel_failed = cause }, null);
}

pub fn on_notice(state: *State, index: u8, notice: *const connection_module.Notice) void {
    add(state, index, .{ .notice = notice.severity }, .init(notice.state, notice.message));
}

pub fn on_replication_late(state: *State, index: u8, kept_bytes: u64, limit_bytes: u64) void {
    add(state, index, .{ .replication_late = .{ .kept_bytes = kept_bytes, .limit_bytes = limit_bytes } }, null);
}

/// A connection has the request.
pub fn on_sent(state: *const State, index: u8, request: *RequestSlot) void {
    const span = &request.span;
    // A LISTEN and a replication go out again after each reconnect.
    if (span.sent_ns == null) span.sent_ns = state.now.monotonic_ns;
    const slot = state.connections.get(index);
    span.endpoint = slot.endpoint;
    span.server = if (slot.connection.settings.is_standby) .replica else .primary;
    span.process_id = process_of(slot);
}

/// The server answered the request.
pub fn on_answer(state: *const State, request: *RequestSlot) void {
    if (request.span.answered_ns == null) request.span.answered_ns = state.now.monotonic_ns;
}

/// The request has ended. Its span is whole.
pub fn on_request_ended(state: *const State, request: *RequestSlot, rows: u64) void {
    const span = &request.span;
    span.ended_ns = state.now.monotonic_ns;
    span.rows = rows;
    span.sql = sql_of(state, request);
    if (request.request.kind == .statements and request.channel == null) span.statement_count = @intCast(request.request.parts.len);
}

fn sql_of(state: *const State, slot: *const RequestSlot) []const u8 {
    // A channel can end before its first command.
    if (slot.channel) |*channel| return channel.listen;
    return switch (slot.request.kind) {
        .statements => switch (slot.request.parts[0].statement) {
            .declared => |index| state.memory.statements[index].sql,
            .dynamic => |*dynamic| dynamic.sql,
            .copy => |*copy| copy.sql,
        },
        .script, .rollback_to => slot.request.script,
        .commit => "COMMIT",
        .rollback => "ROLLBACK",
        .probe => unreachable,
    };
}
