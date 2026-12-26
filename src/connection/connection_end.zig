//! How each request of a connection ends: by an answer of the server, with the connection, or because it must not run.
//! The oldest request ends first.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection.zig");
const progress = @import("progress.zig");
const send = @import("connection_send.zig");
const server_error = @import("server_error.zig");
const Connection = connection.Connection;
const Ended = connection.Ended;
const Event = connection.Event;
const Pending = connection.Pending;
const ServerError = server_error.ServerError;

/// Takes the oldest request from the queue, whose progress has come to `end`.
pub fn pop(self: *Connection, end: *const progress.End) Ended {
    assert(self.queue_count > 0);
    const lacks_commit = is_void(self, &self.queue[0]);
    const ended: Ended = .{
        .request = self.queue[0].request,
        .part = end.part,
        .begins_left = end.begins_left,
        .cause = if (lacks_commit) end.cause orelse .transaction_aborted else end.cause,
        .outcome = if (lacks_commit) .not_committed else end.outcome,
        .rows = end.rows,
        // The error that follows wrong types is the server's answer to a refused COPY.
        .server = if (has_error_of_oldest(self) and end.cause != .type_mismatch) self.server_error.store_view() else null,
        .warning = take_warning(self),
    };
    self.queue_count -= 1;
    self.written_count -|= 1;
    if (self.queue_count > 0) std.mem.copyForwards(Pending, self.queue[0..self.queue_count], self.queue[1..][0..self.queue_count]);
    return ended;
}

pub fn take_warning(self: *Connection) ?*const ServerError {
    defer self.has_warning = false;
    return if (self.has_warning) self.warning.store_view() else null;
}

/// Whether the request is a commit that commits nothing: it rolls back, or the server has no transaction.
fn is_void(self: *const Connection, pending: *const Pending) bool {
    return pending.request.kind == .commit and (pending.cursor.rolls_back or self.lacks_transaction);
}

fn has_error_of_oldest(self: *const Connection) bool {
    const is_reported = self.phase != .closing or self.has_ended_by_close;
    return self.queue[0].progress.unusual.has_error or (self.is_error_of_close and !is_reported);
}

/// The end of the oldest request, or of the connection once no request is left.
pub fn next_end(self: *Connection) *const Event {
    if (self.queue_count == 0) {
        self.phase = .closed;
        return self.give(.{ .closed = .{
            .cause = self.close_cause,
            .server = if (self.is_error_of_close) self.server_error.store_view() else null,
            .tls = self.tls_failure,
        } });
    }
    const end = self.queue[0].progress.end_at_loss(self.close_cause.of_request(!self.has_ended_by_close), .{
        .is_whole = is_given(self, &self.queue[0]),
        .is_commit_whole = is_commit_given(self),
    });
    const event = self.give(.{ .ended = pop(self, &end) });
    // A request that reads the position has no program that learns the cause.
    self.has_ended_by_close = self.has_ended_by_close or !event.ended.request.reads_position;
    return event;
}

fn is_given(self: *const Connection, pending: *const Pending) bool {
    const end_at = pending.end_at orelse return false;
    return end_at <= self.output.given;
}

/// Whether the server can have a commit that commits. The connection has one at most.
fn is_commit_given(self: *const Connection) bool {
    for (self.queue[0..self.queue_count]) |*pending| {
        if (pending.request.kind == .commit) return is_given(self, pending) and !is_void(self, pending);
    }
    return false;
}

/// Whether the oldest request must not run. It then ends without a word of the server.
pub fn has_unwanted(self: *const Connection) bool {
    return self.queue_count > 0 and send.is_unwanted(self, &self.queue[0]);
}

/// The end of the oldest request when it must not run, or null.
pub fn next_unwanted(self: *Connection) ?*const Event {
    if (!has_unwanted(self)) return null;
    assert(self.written_count == 0);
    const event = self.give(.{ .ended = pop(self, &.{ .cause = .transaction_aborted, .outcome = .not_committed, .rows = 0, .is_session_usable = true }) });
    send.fill(self);
    return event;
}
