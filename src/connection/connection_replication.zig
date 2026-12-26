//! How a connection serves a replication, whose rules are in `replication/` (docs/design.md §4, "Logical replication").
//! Such a connection takes no request.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const connection_module = @import("connection.zig");
const stream = @import("replication/replication_stream.zig");
const Connection = connection_module.Connection;
const Event = connection_module.Event;
const Replication = @import("replication/replication.zig").Replication;
const Step = @import("replication/replication.zig").Step;

/// The session has started. The connection asks for the slot at once.
pub fn begin(self: *Connection, replication: *Replication) void {
    assert(self.phase == .ready and self.queue_count == 0);
    replication.begin();
    fill(self, replication);
}

/// Writes what the replication has for the server. The places that the program confirms while the socket is busy go out as
/// one.
pub fn fill(self: *Connection, replication: *Replication) void {
    if (self.phase != .ready or !replication.has_due() or !self.output.is_empty()) return;
    var writer = self.output.writer().?;
    // An empty output has space for each command: `Connection.init` checks it.
    replication.write_due(&writer, self.clock_us) catch unreachable;
    self.output.keep(&writer);
}

/// Takes a message that is no error, notice or setting.
pub fn receive(self: *Connection, replication: *Replication, frame: *const wire.Frame) wire.frame.Error!?*const Event {
    const step: Step = switch (frame.tag) {
        .copy_data => try stream.receive(replication, frame.body),
        .copy_both_response => step: {
            _ = try wire.copy.CopyStart.parse(frame.body);
            break :step try replication.begin_stream();
        },
        .ready_for_query => step: {
            _ = try wire.session.TransactionStatus.parse(frame.body);
            break :step try replication.end_answer();
        },
        .row_description => step: {
            _ = try wire.description.RowDescription.parse(frame.body);
            break :step .go_on;
        },
        .command_complete, .copy_done => return end(self, replication, frame),
        else => return error.Malformed,
    };
    return follow(self, replication, step, frame.bytes());
}

/// The end of an answer, or that of the changes: the server then stops.
fn end(self: *Connection, replication: *const Replication, frame: *const wire.Frame) wire.frame.Error!?*const Event {
    if (replication.stage == .streaming) {
        self.close(.ended);
        return null;
    }
    if (frame.tag == .copy_done) return error.Malformed;
    _ = try wire.command_tag.CommandTag.parse(frame.body);
    return null;
}

fn follow(self: *Connection, replication: *Replication, step: Step, bytes: usize) ?*const Event {
    fill(self, replication);
    switch (step) {
        .go_on => return null,
        .replicating => return self.give(.replicating),
        .slot_made => return self.give(.{ .slot_made = &replication.new_slot.? }),
        // The change lies in the input until the next call.
        .change => {
            self.rows_bytes = bytes;
            return self.give(.{ .change = &replication.change });
        },
        .refused => {
            self.close(.unusable);
            return null;
        },
    }
}

/// A row that answers a command.
pub fn take_row(self: *Connection, replication: *Replication, body: []const u8) wire.frame.Error!void {
    assert(self.phase == .ready);
    return replication.take_row(body);
}

/// A message that is longer than the input. Only a change can be one that the program knows of.
pub fn refuse_long(self: *Connection, replication: *Replication) void {
    if (self.phase != .ready) return self.close(.protocol);
    _ = replication.refuse(.row_too_large, null);
    self.close(.unusable);
}

/// Notes an error of the server that no other session can change.
pub fn note_error(self: *const Connection, replication: *Replication, report: *const wire.report.Report) void {
    const is_starting = self.phase == .starting;
    const is_new = !is_starting and (replication.stage == .making_slot or replication.stage == .holding_snapshot);
    if (is_new and replication.slot_outcome == .unknown and report.severity == .failure and Replication.undoes_new_slot(report.state)) replication.slot_outcome = .not_committed;
    // The server says at the login that the user has no right to replicate. Another login error can pass.
    const is_final = if (is_starting) report.state == .insufficient_privilege else is_new or Replication.is_final(report.state);
    if (!is_final) return;
    // Before PostgreSQL 18, a change from before the publication gives this error: `GetPublicationByName` in
    // pg_publication.c.
    const lacks_publication = replication.stage == .streaming and report.state == .undefined_object;
    _ = replication.refuse(if (lacks_publication) .no_publication else .server, null);
}

/// Takes a warning. PostgreSQL 18 and later pass over the changes of a publication that was not there when they came:
/// `LoadPublications` in pgoutput.c.
pub fn note_warning(self: *Connection, replication: *Replication, report: *const wire.report.Report) void {
    if (replication.stage != .streaming or report.state != .object_not_in_prerequisite_state) return;
    _ = replication.refuse(.no_publication, null);
    self.close(.unusable);
}

/// Writes the last place that the program has stored, before the end of the session.
pub fn write_last_status(self: *const Connection, replication: *Replication, writer: *core.Writer) core.Writer.Error!void {
    // A command waits only for bytes before it, and those keep the last words away.
    assert(replication.due.command == .none);
    replication.request_status(false);
    try replication.write_due(writer, self.clock_us);
}
