//! The TLS of a simulated server, in front of its `Server`. stdx's server side does the cryptography. A test
//! can give it a wrong certificate, or an answer that is not the one of a real server.
const std = @import("std");
const assert = std.debug.assert;
const certificates = @import("certificates.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const server_module = @import("server.zig");
const stdx = @import("stdx");
const tls = stdx.crypto.tls;

const cookie_key: [tls.c.CH_SRV_COOKIE_KEY_LEN]u8 = @splat(1);
const known_protocols = [_][]const u8{constants.tls_protocol};

pub const Options = struct {
    identity: *const certificates.Identity,
    /// What the server says when the client asks for TLS.
    answer: []const u8 = &.{constants.accept_tls},
    /// Whether the client starts with TLS and does not ask.
    is_direct: bool = false,
    /// Whether the server knows the name of the protocol. PostgreSQL does from version 17 on.
    knows_protocol: bool = true,
    /// The groups of the server, or none for all that stdx has. PostgreSQL before 18 takes P-256 alone.
    groups: []const tls.Group = &.{},
    /// Whether the server says that its stream ends. A crash says nothing.
    says_end: bool = true,
    /// Whose certificates the server takes. Null for a server that asks for none.
    clients: ?Clients = null,
};

pub const Clients = struct {
    /// The authorities of the clients. PostgreSQL has them in the file of `ssl_ca_file`.
    anchors: []const tls.TrustAnchor = &.{},
    unix_seconds: u64 = certificates.valid_at,
    /// Whether the handshake fails for a client with no certificate. PostgreSQL goes on, and refuses that client later,
    /// when its pg_hba.conf asks for a certificate. PgBouncer refuses it here.
    is_required: bool = false,
};

fn now_seconds(pointer: ?*anyopaque) callconv(.c) u64 {
    const server: *const TlsServer = @ptrCast(@alignCast(pointer.?));
    return server.options.clients.?.unix_seconds;
}

pub const TlsServer = struct {
    options: Options,
    crypto: stdx.crypto.Context,
    server: *server_module.Server,
    session: tls.Server(.{ .chain_max = limits.certificates_max, .anchors_max = 1, .crls_max = 0 }) = undefined,
    phase: enum { asked, handshake, open, ended } = .asked,
    handshake: [limits.handshake_bytes_max]u8 = undefined,
    server_name: [limits.server_name_bytes_max]u8 = undefined,
    input: [limits.stream_bytes_max]u8 = undefined,
    input_len: usize = 0,
    output: [limits.stream_bytes_max]u8 = undefined,
    output_len: usize = 0,
    /// Whether the client said that its stream ends.
    has_end: bool = false,

    /// Starts where it lies, and does not move after this.
    pub fn init(self: *TlsServer, server: *server_module.Server, crypto: stdx.crypto.Context, options: *const Options) !void {
        self.* = .{ .options = options.*, .crypto = crypto, .server = server };
        if (options.is_direct) try self.start_handshake();
    }

    fn start_handshake(self: *TlsServer) !void {
        const identity = self.options.identity;
        const chain = identity.chain.certs;
        var values: tls.ServerOptions = .{
            .ecdsa_p256 = if (identity.is_rsa) null else .{ .chain = chain, .public_key = &identity.p256.public_key, .private_key = &identity.p256.private_key },
            .rsa_pss = if (identity.is_rsa) .{ .chain = chain, .public_key = identity.rsa.public_key(), .private_key = &identity.rsa } else null,
            .cookie_key = &cookie_key,
            .alpn = if (self.options.knows_protocol) &known_protocols else &.{},
            .groups = self.options.groups,
        };
        if (self.options.clients) |*clients| {
            values.client_auth = if (clients.is_required) .required else .optional;
            values.client_anchors = clients.anchors;
            values.clock = .{ .now_seconds = now_seconds, .clock_io = self };
        }
        try self.session.init(self.crypto, &values, &self.server_name, &self.handshake);
        self.phase = .handshake;
    }

    /// Takes bytes of the client, and answers them.
    pub fn receive(self: *TlsServer, bytes: []const u8, now_ns: u64) !void {
        assert(bytes.len <= self.input.len - self.input_len);
        @memcpy(self.input[self.input_len..][0..bytes.len], bytes);
        self.input_len += bytes.len;
        if (self.phase == .asked) try self.answer_request();
        if (self.phase == .handshake) self.shake_hands();
        if (self.phase == .open) self.open_records(now_ns);
        self.flush();
    }

    fn answer_request(self: *TlsServer) !void {
        const request_bytes = constants.tls_request_bytes;
        if (self.input_len < request_bytes) return;
        const code = std.mem.readInt(u32, self.input[constants.length_bytes..request_bytes], .big);
        if (code != constants.tls_request) return self.fault("the client goes on without TLS");
        self.drop_input(request_bytes);
        self.put(self.options.answer);
        if (self.options.answer[0] != constants.accept_tls) return self.end();
        try self.start_handshake();
    }

    fn shake_hands(self: *TlsServer) void {
        const progress = self.session.record_in(self.input[0..self.input_len], self.output[self.output_len..]) catch {
            // The client refused the certificate, or it broke the protocol. The output has the alert.
            self.output_len += self.session.output_len();
            return self.end();
        };
        self.output_len += progress.written;
        self.drop_input(progress.consumed);
        if (self.session.state() != .connected) return;
        self.phase = .open;
        self.server.has_client_certificate = self.session.client_auth() != null;
    }

    fn open_records(self: *TlsServer, now_ns: u64) void {
        var reply: [tls.alert_record_len]u8 = undefined;
        // Each pass takes a record, which has a byte at least.
        for (0..self.input_len + 1) |_| {
            const read = self.session.read(self.input[0..self.input_len], &reply) catch return self.end();
            if (read.plaintext.len > 0) self.server.receive(read.plaintext, now_ns);
            if (read.consumed == 0) return;
            self.drop_input(read.consumed);
            if (!read.peer_closed) continue;
            self.has_end = true;
            return self.server.end_of_input(now_ns);
        }
        unreachable;
    }

    /// Seals what the server behind this one has sent.
    pub fn flush(self: *TlsServer) void {
        if (self.phase != .open) return;
        if (self.server.flushed_len > 0) {
            const free = self.output[self.output_len..];
            const messages = self.server.take_output(free[tls.plaintext_offset..]);
            var key_update: [tls.key_update_record_len]u8 = undefined;
            const sealed = self.session.seal(free, messages.len, &key_update) catch unreachable;
            assert(sealed.side.len == 0 and self.server.flushed_len == 0);
            self.output_len += sealed.records.len;
        }
        if (self.server.phase != .ended) return;
        if (self.options.says_end) self.output_len += self.session.end(self.output[self.output_len..]) catch unreachable;
        self.end();
    }

    fn end(self: *TlsServer) void {
        self.server.end_session();
        self.phase = .ended;
    }

    fn fault(self: *TlsServer, violation: []const u8) void {
        self.server.violation = violation;
        self.end();
    }

    fn put(self: *TlsServer, bytes: []const u8) void {
        @memcpy(self.output[self.output_len..][0..bytes.len], bytes);
        self.output_len += bytes.len;
    }

    fn drop_input(self: *TlsServer, count: usize) void {
        std.mem.copyForwards(u8, &self.input, self.input[count..self.input_len]);
        self.input_len -= count;
    }

    /// Takes the bytes that the server sent.
    pub fn take_output(self: *TlsServer, buffer: []u8) []const u8 {
        const count = @min(buffer.len, self.output_len);
        @memcpy(buffer[0..count], self.output[0..count]);
        std.mem.copyForwards(u8, &self.output, self.output[count..self.output_len]);
        self.output_len -= count;
        return buffer[0..count];
    }
};
