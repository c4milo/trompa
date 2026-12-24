//! How a connection starts TLS, reads through it and ends it (docs/design.md §10).
const assert = @import("std").debug.assert;
const tls = @import("tls");
const wire = @import("wire");
const connection_module = @import("connection.zig");
const limits = @import("limits.zig");
const connection_replication = @import("connection_replication.zig");
const send = @import("connection_send.zig");
const Connection = connection_module.Connection;

/// Asks for TLS, or starts it at once. The startup message, which has `startup_bytes`, waits for the end of
/// the handshake.
pub fn begin(self: *Connection, session: *tls.Session, startup_bytes: usize) error{NoSpaceLeft}!void {
    assert(self.input.buffer.len > tls.limits.record_bytes_max + wire.constants.header_bytes);
    const least = @max(tls.sealed_bytes_max(startup_bytes), wire.constants.tls_request_bytes + tls.limits.flight_bytes_max);
    if (self.output.buffer.len < least) return error.NoSpaceLeft;
    assert(self.replication == null or self.output.buffer.len >= tls.sealed_bytes_max(limits.replication_command_bytes_max));
    self.session = session;
    if (session.start == .direct) return start_handshake(self);
    var writer = self.output.writer().?;
    try wire.client.tls_request(&writer);
    self.output.keep(&writer);
    self.input.channel = .answer;
    self.phase = .tls_requested;
}

/// Takes the one byte that answers the request for TLS. An error message can come in its place. Nothing has
/// proved who sent it, so the program does not get its text (CVE-2024-10977).
pub fn take_answer(self: *Connection) void {
    const answer = self.input.messages();
    if (answer.len == 0) return if (self.input.is_ended) self.close(.ended);
    assert(answer.len == 1);
    const reply = wire.session.TlsReply.parse(answer[0]) catch return self.close(.tls_refused);
    if (reply == .refused) return self.close(.tls_refused);
    self.input.drop_messages(answer.len);
    start_handshake(self);
}

fn start_handshake(self: *Connection) void {
    self.input.channel = .tls;
    self.phase = .tls_handshake;
    shake_hands(self);
}

/// Takes the records that have come. The startup message goes out with the client's last ones.
pub fn shake_hands(self: *Connection) void {
    const session = self.session.?;
    // The answer to the server needs space, which comes with `sent`.
    const space = self.output.record_space();
    if (space.len >= tls.limits.flight_bytes_max) {
        const progress = session.shake_hands(self.input.records(), space) catch return self.close(.tls);
        self.input.take_record(progress.taken, "");
        self.output.keep_records(progress.written);
        if (session.is_connected()) return start_session(self, session);
    }
    if (self.input.is_ended) self.close(.ended);
}

fn start_session(self: *Connection, session: *tls.Session) void {
    self.output.session = session;
    self.phase = .starting;
    switch (self.start.login) {
        .trust, .oauth, .clear_text => {},
        .scram => |exchange| exchange.bind(session.binding()),
    }
    send.fill(self);
}

/// Opens the next record. False says that it is not whole, or that there is no TLS.
pub fn open_record(self: *Connection) bool {
    const session = self.output.session orelse return false;
    const opened = session.open(self.input.records()) catch {
        self.close(.tls);
        return true;
    };
    self.input.take_record(opened.taken, opened.messages);
    // What follows the server's last record is not from the server.
    if (opened.is_last) self.input.is_ended = true;
    return opened.taken > 0;
}

/// Ends the session, and gives what the server should still hear. Nothing can follow bytes that the socket
/// has not taken: a part of them may be on its way, and the rest of a request must not reach the server.
pub fn end(self: *Connection, says_terminate: bool) []const u8 {
    self.output.drop_waiting();
    const is_clear = self.output.is_empty();
    if (self.close_cause == .tls) self.tls_failure = self.session.?.failure();
    if (is_clear and says_terminate) write_terminate(self);
    const last = if (self.session) |session| session.end() else "";
    if (!is_clear) return "";
    const space = self.output.record_space();
    if (last.len <= space.len) {
        @memcpy(space[0..last.len], last);
        self.output.keep_records(last.len);
    }
    return self.output.buffer[self.output.start..self.output.end];
}

fn write_terminate(self: *Connection) void {
    var writer = self.output.writer() orelse return;
    if (self.replication) |replication| connection_replication.write_last_status(self, replication, &writer) catch return;
    wire.client.terminate(&writer) catch return;
    self.output.keep(&writer);
    _ = self.output.give() catch self.output.drop_waiting();
}
