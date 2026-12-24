//! The short way of most requests through a connection. A plain request (`progress_plain.zig`) goes out in one step when it is
//! one statement that the server has prepared, and the connection takes the messages that most answers are made of. All
//! others go through `connection_send.zig` and `connection_receive.zig`. So this holds no rule of its own, and it is here for
//! speed alone (docs/performance.md, "One query").
const std = @import("std");
const assert = std.debug.assert;
const wire = @import("wire");
const connection_end = @import("connection_end.zig");
const connection_receive = @import("connection_receive.zig");
const progress_plain = @import("progress_plain.zig");
const write_cursor = @import("write_cursor.zig");
const Connection = @import("connection.zig").Connection;
const Event = @import("connection.zig").Event;
const Request = @import("request.zig").Request;
const Progress = @import("progress.zig").Progress;
const Tag = wire.frame.Tag;
const TransactionStatus = wire.session.TransactionStatus;

/// The state of a request of one statement that the server has, before its answer.
const progress_at_start: Progress = .init(&.{ .kind = .statements, .part_count = 1 });

/// Writes a request that is one statement alone, which the server has prepared. No other request is there. False when it is
/// another one, or when the output has no space for it: nothing is written then.
pub fn submit(self: *Connection, request: *const Request) bool {
    assert(self.queue_count == 0 and self.written_count == 0);
    if (request.kind != .statements or request.is_in_transaction or request.parts.len != 1 or self.copy_refusal != .none) return false;
    const part = &request.parts[0];
    if (part.statement != .declared or !self.prepared.isSet(part.statement.declared)) return false;
    var writer = self.output.writer() orelse return false;
    write_cursor.write_alone(&writer, part) catch return false;
    self.queue[0] = .{
        .request = request,
        .progress = progress_at_start,
        .cursor = .at_end,
        .has_started = true,
        .end_at = self.output.place(&writer),
    };
    self.queue_count = 1;
    self.written_count = 1;
    self.is_spoiled = false;
    self.lacks_transaction = false;
    self.output.keep(&writer);
    return true;
}

/// Whether the oldest request is plain, so that `next` can read its answer.
pub fn is_plain(self: *const Connection) bool {
    if (self.phase != .ready or self.queue_count == 0 or self.long_row_left > 0 or self.copy_writer.internal.phase != .none) return false;
    return self.queue[0].progress.is_plain() and !connection_end.has_unwanted(self);
}

/// The next event of a plain request. Null says that the message at the start of the input is not whole, or that it is not a
/// usual one.
pub fn next(self: *Connection) ?*const Event {
    const progress = &self.queue[0].progress;
    const body_bytes_max = self.input.body_bytes_max();
    const messages = self.input.messages();
    var rest = messages;
    // Each pass takes a message.
    for (0..messages.len) |_| {
        const len = wire.frame.whole_len(rest, body_bytes_max) orelse break;
        const body = rest[wire.constants.header_bytes..len];
        switch (rest[0]) {
            @intFromEnum(Tag.bind_complete) => if (body.len > 0 or !progress_plain.on_bind_complete(progress)) break,
            @intFromEnum(Tag.data_row) => {
                const rows_len = wire.row.whole_rows_len(rest, body_bytes_max);
                if (rows_len == 0 or !progress_plain.takes_row(progress)) break;
                self.input.drop_messages(messages.len - rest.len);
                return connection_receive.give_rows(self, rest[0..rows_len]);
            },
            @intFromEnum(Tag.command_complete) => {
                const tag = wire.command_tag.CommandTag.parse(body) catch break;
                if (connection_receive.command_of(tag.text) != .other or !progress_plain.on_complete(progress, tag.rows)) break;
            },
            @intFromEnum(Tag.ready_for_query) => {
                const status = TransactionStatus.parse(body) catch break;
                const outcome = progress_plain.outcome_at_ready(progress, status) orelse break;
                self.input.drop_messages(messages.len - rest.len + len);
                return connection_receive.end_request(self, &.{
                    .cause = null,
                    .outcome = outcome,
                    .rows = progress.rows,
                    .part = progress.mismatched_part orelse progress.part,
                    .is_session_usable = true,
                    .is_transaction_open = status != .idle,
                });
            },
            else => break,
        }
        rest = rest[len..];
    }
    self.input.drop_messages(messages.len - rest.len);
    return null;
}
