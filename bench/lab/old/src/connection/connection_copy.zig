//! What a connection does with the data of a COPY from the client (docs/design.md §4, "COPY", and §6, rules 15 and
//! 16).
const assert = @import("std").debug.assert;
const connection_module = @import("connection.zig");
const progress_copy = @import("progress_copy.zig");
const send = @import("connection_send.zig");
const Connection = connection_module.Connection;
const Event = connection_module.Event;
const Pending = connection_module.Pending;

/// The server waits for the data.
pub fn start(self: *Connection, pending: *Pending) void {
    self.copy_writer.internal.expect(pending.request.copy().?.check);
    pending.cursor.answer_copy(.copying);
}

/// Gives the program the writer for its data, once the socket has taken all that came before.
pub fn give_writer(self: *Connection) ?*const Event {
    if (self.copy_writer.internal.phase != .due or !self.output.is_empty()) return null;
    self.copy_writer.internal.open(&self.output.writer().?);
    return self.give(.{ .copy_writable = &self.copy_writer });
}

/// Sends what the program wrote. When `waits` is true, the program gets the writer again only after `go_on`.
pub fn take_writer_back(self: *Connection, waits: bool) void {
    if (!self.copy_writer.internal.is_given()) return;
    const is_finished = self.copy_writer.internal.phase == .finished;
    self.output.keep(self.copy_writer.internal.close(waits));
    if (!is_finished) return;
    const pending = &self.queue[0];
    assert(self.written_count == 0);
    progress_copy.finish(&pending.progress);
    pending.cursor.finish_copy();
    pending.end_at = self.output.written;
    self.written_count = 1;
    // The end of its transaction can wait behind it.
    send.fill(self);
}

/// Stops the COPY that the oldest request is, so that nothing of it stays. The caller also asks for a cancel, because
/// the server can be busy with something other than the data.
pub fn refuse(self: *Connection) void {
    if (self.phase != .ready or self.queue_count == 0) return;
    const pending = &self.queue[0];
    if (pending.request.copy() == null) return;
    self.copy_writer.internal.end();
    if (!progress_copy.refuse(&pending.progress)) return;
    pending.cursor.answer_copy(.copy_fail);
    send.fill(self);
}
