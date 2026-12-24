//! Runs the connection that carries a cancel, in cleartext and over TLS.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const sim = @import("sim");
const tls = @import("tls");
const wire = @import("wire");
const limits = @import("limits.zig");
const tls_fixtures = @import("tls_fixtures.zig");
const Connection = connection.Connection;

const process_id: u32 = 77;
const input_bytes: usize = 64;

/// A connection that asks the server to cancel what the session `process_id` runs.
const Cancel = struct {
    fixture: tls_fixtures.Fixture = undefined,
    database: sim.Database = .{},
    server: sim.Server = undefined,
    tls_server: sim.TlsServer = undefined,
    client_random: sim.random.Counter = .{},
    server_random: sim.random.Counter = .{ .count = std.math.maxInt(u32) },
    session: tls.Session = undefined,
    handshake: tls.HandshakeMemory = undefined,
    connection: Connection = undefined,
    input: [tls.limits.record_bytes_max + input_bytes]u8 = undefined,
    output: [limits.tls_output_bytes_max]u8 = undefined,

    fn start(self: *Cancel, is_secure: bool) !void {
        self.* = .{};
        self.server.init(&.{}, &self.database, .{});
        self.connection = .init(&.{ .input = &self.input, .output = &self.output, .statements = &.{} });
        const key: wire.session.CancelKey = .{ .process_id = process_id, .secret = "secr" };
        if (!is_secure) return self.connection.open_cancel(.cleartext, &key);
        try self.fixture.load(.good, .web);
        const known = self.fixture.options();
        try self.tls_server.init(&self.server, self.server_random.context(), &known.server);
        try self.session.init(&.{ .crypto = self.client_random.context(), .trust = known.trust, .unix_seconds = known.unix_seconds, .memory = &self.handshake });
        try self.connection.open_cancel(.{ .tls = &self.session }, &key);
    }

    /// Moves what each side has for the other. Returns whether something moved.
    fn move(self: *Cancel, is_secure: bool) !bool {
        const bytes = self.connection.send_buffer();
        const is_moved = bytes.len > 0;
        if (is_secure) try self.tls_server.receive(bytes, 0) else self.server.receive(bytes, 0);
        self.connection.sent(bytes.len);
        if (is_secure) self.tls_server.flush();
        const buffer = self.connection.receive_buffer();
        const answer = if (is_secure) self.tls_server.take_output(buffer) else self.server.take_output(buffer);
        self.connection.received(answer.len);
        return is_moved or answer.len > 0;
    }
};

test "a cancel names the session, and its connection ends when the server ends it" {
    var cancel: Cancel = undefined;
    for ([_]bool{ false, true }) |is_secure| {
        try cancel.start(is_secure);
        const closed = for (0..limits.rounds_max) |round| {
            if (cancel.connection.next()) |event| break event.closed;
            // Before that, the caller can end the connection with no effect on the other session.
            try testing.expect(cancel.connection.has_asked or cancel.server.cancel_request == null);
            // The end of TLS says that the server is done, and so does the end of the stream.
            if (!try cancel.move(is_secure)) cancel.connection.end_of_stream();
            // The first message over TLS does not name the session.
            if (round == 0) try testing.expectEqual(!is_secure, cancel.connection.has_asked);
        } else return error.TooManyRounds;
        try testing.expectEqual(.ended, closed.cause);
        try testing.expect(cancel.connection.has_asked);
        try testing.expectEqual(process_id, cancel.server.cancel_request);
        try testing.expectEqual(null, cancel.server.violation);
    }
}
