//! How a connection takes the messages of the server (docs/design.md §6, rules 2 to 7).
const std = @import("std");
const assert = std.debug.assert;
const value = @import("value");
const wire = @import("wire");
const progress_module = @import("progress.zig");
const connection_module = @import("connection.zig");
const connection_copy = @import("connection_copy.zig");
const connection_end = @import("connection_end.zig");
const connection_tls = @import("connection_tls.zig");
const send = @import("connection_send.zig");
const Connection = connection_module.Connection;
const Event = connection_module.Event;
const Message = wire.Message;
const Pending = connection_module.Pending;
const Received = progress_module.Received;

/// The next event of the messages that have arrived. Null says that the next message is not whole, or that
/// the connection closed. An event is large, so each function here gives its address and not a copy.
pub fn next(self: *Connection) ?*const Event {
    // Each pass takes a message or a record, so the bytes that wait bound the loop.
    for (0..self.input.buffer.len + 1) |_| {
        switch (find(self) catch return violate(self)) {
            .incomplete => if (!connection_tls.open_record(self)) return wait(self),
            .too_long => |long| start_long_row(self, &long),
            .frame => |frame| {
                if (take(self, &frame)) |event| return event;
            },
        }
        if (self.phase == .closing) return null;
    }
    unreachable;
}

/// The message at the start of the input, after what is left of a long row.
fn find(self: *Connection) wire.frame.Error!wire.frame.Next {
    if (!drop_long_row(self)) return .incomplete;
    return wire.frame.next(self.input.messages(), self.input.body_bytes_max());
}

/// The input ends before a message does. That is the end when nothing more can arrive.
fn wait(self: *Connection) ?*const Event {
    if (self.input.is_ended) self.close(.ended);
    return null;
}

fn violate(self: *Connection) ?*const Event {
    self.close(.protocol);
    return null;
}

/// Drops what has arrived of a long row. False says that more of it must arrive.
fn drop_long_row(self: *Connection) bool {
    const count = @min(self.long_row_left, self.input.messages().len);
    self.input.drop_messages(count);
    self.long_row_left -= count;
    return self.long_row_left == 0;
}

/// Only a row or the data of a COPY can be longer than the input.
fn start_long_row(self: *Connection, long: *const wire.frame.TooLong) void {
    const message: Received = switch (long.tag) {
        .data_row => .long_row,
        .copy_data => .long_copy_data,
        else => return self.close(.protocol),
    };
    if (self.phase != .ready or self.queue_count == 0) return self.close(.protocol);
    _ = self.queue[0].progress.receive(message) catch return self.close(.protocol);
    self.long_row_left = wire.constants.header_bytes + long.body_bytes;
}

/// Takes one whole message out of the input.
fn take(self: *Connection, frame: *const wire.Frame) ?*const Event {
    const message = Message.parse(frame) catch return violate(self);
    const event = switch (message) {
        .notice_response => |*report| on_notice(self, report, frame.bytes()),
        .parameter_status => |*setting| change_setting(self, setting),
        .notification_response => |*notification| on_notification(self, notification, frame.bytes()),
        .error_response => |*report| on_error(self, report),
        else => if (self.phase == .starting) on_start(self, &message) else on_request(self, &message),
    };
    // The rows stay in the input until the next call, and `rows_bytes` counts them.
    if (self.rows_bytes == 0) self.input.drop_messages(frame.bytes());
    return event;
}

/// The last warning of a request goes out with its end. It can say that a commit is not on a standby. A notice lies in
/// the input, as rows do.
fn on_notice(self: *Connection, report: *const wire.report.Report, bytes: usize) ?*const Event {
    if (report.severity == .warning and self.queue_count > 0) {
        self.warning.store(report);
        self.has_warning = true;
    }
    if (!self.hears_notices) return null;
    self.rows_bytes = bytes;
    return self.give(.{ .notice = report.* });
}

/// A notification can come between any two messages. It lies in the input, as rows do.
fn on_notification(self: *Connection, notification: *const wire.session.Notification, bytes: usize) ?*const Event {
    if (self.phase == .starting and self.start.stage != .greeting) return violate(self);
    if (self.phase != .ready or !self.hears_notifications) return null;
    self.rows_bytes = bytes;
    return self.give(.{ .notification = notification.* });
}

fn change_setting(self: *Connection, setting: *const wire.session.Setting) ?*const Event {
    if (self.start.stage == .authenticating) return violate(self);
    self.settings.set(setting);
    if (!self.settings.is_utf8) self.close(.encoding);
    return null;
}

fn on_start(self: *Connection, message: *const Message) ?*const Event {
    const has_started = self.start.receive(message, &self.key) catch {
        self.close(switch (self.start.refusal) {
            .protocol => .protocol,
            .authentication => .authentication,
            .version => .version,
        });
        return null;
    };
    send.fill(self);
    if (!has_started) return null;
    self.phase = .ready;
    return self.give(.started);
}

fn on_error(self: *Connection, report: *const wire.report.Report) ?*const Event {
    // A word that is not known counts as FATAL, because the server may have ended the session.
    if (report.severity != .failure) return on_fatal(self, report);
    if (self.phase == .starting or self.queue_count == 0) return on_fatal(self, report);
    const progress = &self.queue[0].progress;
    if (!progress.has_error) self.server_error.store(report);
    forget_statements(self, report);
    const kind: @FieldType(Received, "failure") = if (report.state == .in_failed_sql_transaction) .aborted_transaction else .other;
    _ = progress.receive(.{ .failure = kind }) catch return violate(self);
    // The server takes no more data, and it waits for the Sync of a COPY.
    self.copy_writer.internal.end();
    if (progress.copy != .none) send.fill(self);
    return null;
}

fn on_fatal(self: *Connection, report: *const wire.report.Report) ?*const Event {
    // An ERROR of the same request says more about it than the end of the session does.
    const has_error = self.queue_count > 0 and self.queue[0].progress.has_error;
    if (!has_error) self.server_error.store(report);
    self.is_error_of_close = !has_error;
    self.close(.server);
    return null;
}

/// The server has lost a statement, or its plan gives other columns now. The next use prepares it again.
fn forget_statements(self: *Connection, report: *const wire.report.Report) void {
    if (report.state != .invalid_sql_statement_name and report.state != .feature_not_supported) return;
    for (self.queue[0].request.parts) |*part| switch (part.statement) {
        .declared => |statement| self.prepared.unset(statement),
        .dynamic, .copy => {},
    };
}

fn on_request(self: *Connection, message: *const Message) ?*const Event {
    if (self.queue_count == 0) return violate(self);
    const received = received_of(self, message) orelse return violate(self);
    const pending = &self.queue[0];
    const step = pending.progress.receive(received) catch return violate(self);
    // The Sync of a COPY goes out as soon as the server says that it takes no data.
    if (pending.progress.copy != .none) send.fill(self);
    switch (step) {
        .go_on => return null,
        .row => return collect_rows(self),
        .data => return collect_data(self),
        .take_data => connection_copy.start(self, pending),
        .prepared => |part| self.prepared.set(pending.request.parts[part].statement.declared),
        .run => {
            pending.cursor.run();
            send.fill(self);
        },
        .refuse_copy => refuse_copy(self, pending),
        .part_ended => |end| return self.give(.{ .part_ended = .{ .part = end.part, .cause = end.cause, .rows = end.rows, .warning = connection_end.take_warning(self) } }),
        .ended => |end| return end_request(self, &end),
    }
    return null;
}

fn refuse_copy(self: *Connection, pending: *Pending) void {
    if (pending.request.copy() != null) {
        pending.cursor.answer_copy(.copy_fail);
    } else {
        const is_statement = pending.request.kind == .statements;
        self.copy_refusal = if (is_statement and pending.cursor.is_whole()) .with_sync else .alone;
    }
    // What is left of the request goes out behind the refusal. The server drops it, up to its Sync.
    send.fill(self);
}

fn end_request(self: *Connection, end: *const progress_module.End) *const Event {
    // The server has no error to say that the transaction must not commit.
    if (end.cause == .type_mismatch) self.spoil();
    if (self.queue[0].request.kind == .statements and !end.is_transaction_open) {
        self.lacks_transaction = true;
        self.spoil();
    }
    const event = self.give(.{ .ended = connection_end.pop(self, end) });
    if (!end.is_session_usable) self.close(.unusable);
    // The next request can wait for this one, whose statements could not be described.
    send.fill(self);
    return event;
}

/// What a message means to the state of a request, or null when no request can get it.
fn received_of(self: *Connection, message: *const Message) ?Received {
    const pending = &self.queue[0];
    return switch (message.*) {
        .parse_complete => .parse_complete,
        .bind_complete => .bind_complete,
        .close_complete => .close_complete,
        .parameter_description => |*parameters| .{ .parameters = are_parameters_right(self, parameters) },
        .row_description => |*columns| .{ .columns = are_columns_right(self, columns) },
        .no_data => .{ .columns = are_columns_right(self, &.{ .column_count = 0, .bytes = "" }) },
        .data_row => |*row| if (row.column_count == columns_expected(self) or pending.request.kind == .script) .row else null,
        .command_complete => |*tag| .{ .complete = .{ .command = command_of(tag.text), .rows = tag.rows } },
        .empty_query_response => .empty_query,
        .copy_in_response => |*copy| if (is_copy_right(self, copy)) .copy_in else null,
        .copy_out_response => .copy_out,
        .copy_data => .copy_data,
        .copy_done => .copy_done,
        .ready_for_query => |status| .{ .ready = status },
        else => null,
    };
}

/// PREPARE TRANSACTION leaves the commit to a later command, so it is no commit either.
fn command_of(tag: []const u8) progress_module.Command {
    if (std.mem.eql(u8, tag, "COMMIT")) return .commit;
    const is_rollback = std.mem.eql(u8, tag, "ROLLBACK") or std.mem.eql(u8, tag, "PREPARE TRANSACTION");
    return if (is_rollback) .rollback else .other;
}

/// The statement that the server describes or runs, or null for SQL that is known only at run time.
fn description_of(self: *const Connection) ?*const value.Description {
    const pending = &self.queue[0];
    const parts = pending.request.parts;
    if (pending.progress.part >= parts.len) return null;
    return switch (parts[pending.progress.part].statement) {
        .declared => |index| &self.statements[index],
        .dynamic => null,
        .copy => |*copy| copy.check,
    };
}

fn are_parameters_right(self: *const Connection, described: *const wire.description.ParameterDescription) bool {
    const description = description_of(self) orelse return true;
    if (described.count() != description.parameters.len) return false;
    for (description.parameters, 0..) |*parameter, index| {
        if (!parameter.accepts(described.type_id(@intCast(index)))) return false;
    }
    return true;
}

fn are_columns_right(self: *Connection, described: *const wire.description.RowDescription) bool {
    var columns = described.columns();
    const description = description_of(self) orelse {
        self.column_count = described.column_count;
        for (0..@min(described.column_count, self.column_type_ids.len)) |index| self.column_type_ids[index] = columns.take().type_id;
        return true;
    };
    if (described.column_count != description.columns.len) return false;
    for (description.columns) |*column| {
        if (!column.accepts(columns.take().type_id)) return false;
    }
    return true;
}

/// A load is in the binary format, with a field for each column that the program has.
fn is_copy_right(self: *const Connection, copy: *const wire.copy.CopyStart) bool {
    const own = self.queue[0].request.copy() orelse return true;
    const check = own.check orelse return true;
    return copy.format == .binary and copy.column_count == check.columns.len;
}

fn columns_expected(self: *const Connection) usize {
    const description = description_of(self) orelse return self.column_count;
    return description.columns.len;
}

/// The rows that have arrived whole, from the one at the start of the input on. A message that is no row, or
/// that is not right, waits for the next call.
fn collect_rows(self: *Connection) *const Event {
    const messages = self.input.messages();
    const columns = columns_expected(self);
    var len: usize = 0;
    // Each pass takes the header of a message at least.
    for (0..messages.len / wire.constants.header_bytes + 1) |_| {
        len += row_len(messages[len..], self.input.body_bytes_max(), columns) orelse break;
    }
    assert(len > 0 and len <= messages.len);
    self.rows_bytes = len;
    const part = self.queue[0].progress.part;
    const is_dynamic = self.queue[0].request.parts[part].statement == .dynamic;
    return self.give(.{ .rows = .{
        .part = part,
        .column_type_ids = if (is_dynamic) self.column_type_ids[0..@min(self.column_count, self.column_type_ids.len)] else &.{},
        .messages = messages[0..len],
    } });
}

/// The length of the row at the start of `messages`, or null when there is none that is whole and right.
fn row_len(messages: []const u8, body_bytes_max: usize, columns: usize) ?usize {
    const found = wire.frame.next(messages, body_bytes_max) catch return null;
    if (found != .frame or found.frame.tag != .data_row) return null;
    const row = wire.row.Row.parse(found.frame.body) catch return null;
    return if (row.column_count == columns) found.frame.bytes() else null;
}

/// The data of a COPY that has arrived whole, from the message at the start of the input on.
fn collect_data(self: *Connection) *const Event {
    const messages = self.input.messages();
    var len: usize = 0;
    // Each pass takes the header of a message at least.
    for (0..messages.len / wire.constants.header_bytes + 1) |_| {
        const found = wire.frame.next(messages[len..], self.input.body_bytes_max()) catch break;
        if (found != .frame or found.frame.tag != .copy_data) break;
        len += found.frame.bytes();
    }
    assert(len > 0 and len <= messages.len);
    self.rows_bytes = len;
    return self.give(.{ .copy_data = .{ .internal = .{ .messages = messages[0..len] } } });
}

test "a load goes on only in the binary format, with each of its columns" {
    const Load = value.Load("items", struct { id: i64, name: []const u8 });
    const parts = [_]connection_module.Part{.{ .statement = .{ .copy = .{ .sql = Load.sql, .check = &Load.check } } }};
    var connection: Connection = undefined;
    connection.queue[0].request = &.{ .kind = .statements, .parts = &parts };
    const starts = [_]struct { wire.copy.CopyStart, ?Received }{
        .{ .{ .format = .binary, .column_count = 2 }, .copy_in },
        .{ .{ .format = .text, .column_count = 2 }, null },
        .{ .{ .format = .binary, .column_count = 1 }, null },
    };
    for (&starts) |*start| {
        try std.testing.expectEqual(start[1], received_of(&connection, &.{ .copy_in_response = start[0] }));
    }
}
