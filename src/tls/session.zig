//! One TLS 1.3 session with a server (RFC 9846), over buffers of the caller. stdx does the cryptography. The
//! session has no socket: the caller moves the records, and each record is opened and sealed where it lies.
const std = @import("std");
const assert = std.debug.assert;
const anchors_module = @import("anchors.zig");
const client_certificate = @import("client_certificate.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const stdx = @import("stdx");
const tls = stdx.crypto.tls;

/// A client takes no list of revoked certificates.
const Client = tls.Client(.{ .chain_max = limits.client_certificates_max, .crls_max = 0 });

/// The SHA-256 of a public key, as its certificate holds it (SubjectPublicKeyInfo).
pub const Pin = tls.SpkiPin;

/// Why a side ended the session (RFC 9846 §6.2), such as `certificate_expired` or `unknown_ca`.
pub const Alert = tls.AlertDescription;

/// How the client knows that the server is the right one. Each slice stays where it is until the session ends.
pub const Trust = union(enum) {
    /// The certificate reaches an anchor, is valid now, and carries the server's name.
    verify: struct {
        anchors: []const anchors_module.Anchor,
        /// A DNS name. A certificate is never matched by an address.
        server_name: []const u8,
        /// When there are any, a certificate of the chain must also have one of these keys.
        pins: []const Pin = &.{},
    },
    /// The server has one of these keys. Its certificate can say anything else.
    pins: struct { pins: []const Pin, server_name: ?[]const u8 = null },
};

/// How a session starts.
pub const Start = enum {
    /// The client asks for TLS in cleartext first. Each version of PostgreSQL takes that.
    request,
    /// TLS from the first byte, which takes one round trip less. PostgreSQL 17 and later take it.
    direct,
};

/// The memory that a session needs until it is connected. Then another session can have it.
pub const HandshakeMemory = struct {
    handshake: [limits.handshake_bytes_max]u8 = undefined,
    certificates: [limits.handshake_bytes_max]u8 = undefined,
};

pub const Options = struct {
    crypto: stdx.crypto.Context,
    trust: Trust,
    start: Start = .request,
    /// The time that the certificates are checked at, in seconds from 1970.
    unix_seconds: u64,
    memory: *HandshakeMemory,
    /// What the client shows when the server asks for a certificate. It stays until the session is connected.
    identity: ?*const client_certificate.Identity = null,
};

pub const Failure = struct { alert: Alert, is_from_server: bool };

/// What `shake_hands` did: the bytes of records it took, and the bytes it wrote.
pub const Progress = struct { taken: usize, written: usize };

/// What `open` took: one record, or nothing when it is not whole.
pub const Opened = struct {
    taken: usize,
    /// What the record held. It lies where the record was.
    messages: []const u8,
    /// Whether the server said that it sends nothing more.
    is_last: bool,
};

/// The session failed. `last_bytes` has what the server should still receive.
pub const Error = error{Failed};

pub const Session = struct {
    client: Client,
    /// The hash of the certificate, on the instructions of this CPU.
    scram: stdx.crypto.scram,
    start: Start,
    unix_seconds: u64,
    has_identity: bool,
    end_point: [limits.end_point_bytes_max]u8 = undefined,
    end_point_bytes: usize = 0,
    closing_record: [constants.alert_bytes]u8 = undefined,
    closing_record_len: usize = 0,

    /// Starts a session. It does not move after this. An error says that the caller's options are wrong: no
    /// anchor and no pin, or a name that is no DNS name.
    pub fn init(self: *Session, options: *const Options) error{Invalid}!void {
        self.* = .{ .client = undefined, .scram = options.crypto.scram, .start = options.start, .unix_seconds = options.unix_seconds, .has_identity = options.identity != null };
        // `Client.init` copies it. The session keeps the entries, which are the caller's.
        const anchors: tls.Anchors = .{ .entries = if (options.trust == .verify) options.trust.verify.anchors else &.{} };
        var values: tls.ClientOptions = .{
            .trust = switch (options.trust) {
                .verify => |*verify| .{ .web_pki = .{
                    .anchors = &anchors,
                    .server_name = verify.server_name,
                    .clock = .{ .now_seconds = now_seconds, .clock_io = self },
                    .pins = verify.pins,
                } },
                .pins => |*pinned| .{ .pins = .{ .pins = pinned.pins, .server_name = pinned.server_name } },
            },
            .alpn = &constants.protocols,
            // A session that resumes gets no certificate, so a login could not be bound to it.
            .takes_tickets = false,
            .peer_chain = &options.memory.certificates,
        };
        if (options.identity) |identity| identity.add_to(&values);
        try self.client.init(options.crypto, &values, &options.memory.handshake);
        assert(self.client.state() != .connected);
    }

    fn now_seconds(pointer: ?*anyopaque) callconv(.c) u64 {
        const session: *const Session = @ptrCast(@alignCast(pointer.?));
        return session.unix_seconds;
    }

    pub fn is_connected(self: *const Session) bool {
        return self.client.state() == .connected;
    }

    /// The output that a step of the handshake needs.
    pub fn flight_bytes(self: *const Session) usize {
        return if (self.has_identity) limits.shown_flight_bytes_max else limits.flight_bytes_max;
    }

    /// Takes the whole records that have arrived, and writes the client's answer. The first call has no
    /// record, and writes the client's first message.
    pub fn shake_hands(self: *Session, records: []u8, output: []u8) Error!Progress {
        assert(!self.is_connected());
        assert(output.len >= self.flight_bytes());
        const progress = if (records.len == 0) Progress{ .taken = 0, .written = 0 } else self.take_records(records, output) catch return self.fail_handshake();
        const written = self.client.record_out(output[progress.written..]) catch return self.fail_handshake();
        assert(progress.taken <= records.len and progress.written + written <= output.len);
        if (self.is_connected()) try self.check_connected();
        return .{ .taken = progress.taken, .written = progress.written + written };
    }

    /// With an identity, stdx writes the records that show it at once. Without one, it writes nothing here.
    fn take_records(self: *Session, records: []u8, output: []u8) !Progress {
        if (!self.has_identity) return .{ .taken = try self.client.record_in(records), .written = 0 };
        const progress = try self.client.record_in_flight(records, output);
        return .{ .taken = progress.consumed, .written = progress.written };
    }

    fn fail_handshake(self: *Session) Error {
        // stdx gives its alert here, and an error when the server ended the session with its own.
        self.closing_record_len = self.client.record_out(&self.closing_record) catch 0;
        return error.Failed;
    }

    /// What stdx leaves to its caller once both sides have proved who they are.
    fn check_connected(self: *Session) Error!void {
        if (refusal_of(self.start, self.client.alpn_selected(), self.client.peer_limit())) |alert| {
            self.closing_record_len = self.client.fail(alert, &self.closing_record) catch unreachable;
            return error.Failed;
        }
        const certificate = self.client.peer_certificate(0) orelse return;
        // RFC 5929 defines no hash for some certificates. A login is then not bound.
        const hash = self.scram.tls_server_end_point(&self.end_point, certificate) catch return;
        self.end_point_bytes = hash.len;
    }

    /// The hash of the server's certificate that a login is bound to ("tls-server-end-point"). Null when the
    /// certificate has none.
    pub fn binding(self: *const Session) ?[]const u8 {
        assert(self.is_connected());
        return if (self.end_point_bytes == 0) null else self.end_point[0..self.end_point_bytes];
    }

    /// Opens the first record of `records` where it lies.
    pub fn open(self: *Session, records: []u8) Error!Opened {
        const read = self.client.read(records, &self.closing_record) catch {
            self.closing_record_len = self.client.reply_len();
            return error.Failed;
        };
        assert(read.consumed <= records.len and read.plaintext.len <= read.consumed);
        return .{ .taken = read.consumed, .messages = read.plaintext, .is_last = read.peer_closed };
    }

    /// The most bytes that `seal` can seal in an output of `output_bytes`.
    pub fn message_space(self: *const Session, output_bytes: usize) usize {
        return self.client.writable_len(output_bytes -| constants.key_update_bytes);
    }

    /// Seals the `message_bytes` that lie in `output` after `constants.header_bytes`. The records lie at the
    /// start of `output` then, and this returns their length.
    pub fn seal(self: *Session, output: []u8, message_bytes: usize) Error!usize {
        assert(message_bytes > 0 and message_bytes <= self.message_space(output.len));
        // The server can ask for new keys at any time. That record goes first, so the others move.
        var key_update: [constants.key_update_bytes]u8 = undefined;
        const sealed = self.client.seal(output, message_bytes, &key_update) catch return self.fail_seal(&key_update);
        assert(sealed.records.ptr == output.ptr);
        return put_first(output, sealed.records.len, sealed.side);
    }

    fn fail_seal(self: *Session, side: []const u8) Error {
        self.closing_record_len = @min(self.client.side_len(), self.closing_record.len);
        @memcpy(self.closing_record[0..self.closing_record_len], side[0..self.closing_record_len]);
        return error.Failed;
    }

    /// Ends the session, and leaves no key in it. It gives the record that says so to the server, which is
    /// empty when the server ended the session or never got a key.
    pub fn end(self: *Session) []const u8 {
        if (self.is_connected()) self.closing_record_len = self.client.end(&self.closing_record) catch 0;
        self.client.close();
        return self.closing_record[0..self.closing_record_len];
    }

    /// Why the session failed, when a side said so.
    pub fn failure(self: *const Session) ?Failure {
        if (self.client.alert_received()) |alert| return .{ .alert = alert, .is_from_server = true };
        if (self.client.alert_sent()) |alert| return .{ .alert = alert, .is_from_server = false };
        return null;
    }
};

/// Why a client must not go on with a server that has proved who it is.
fn refusal_of(start: Start, protocol: ?[]const u8, peer_record_bytes: usize) ?Alert {
    if (peer_record_bytes < limits.peer_record_bytes_least) return .illegal_parameter;
    // A server that takes TLS for other protocols too must say that it speaks this one. A server from before
    // PostgreSQL 17 does not know the extension.
    if (start == .direct and protocol == null) return .no_application_protocol;
    return null;
}

/// Puts `first` before the records at the start of `output`, and returns the length of both.
fn put_first(output: []u8, records_bytes: usize, first: []const u8) usize {
    const total = first.len + records_bytes;
    assert(total <= output.len);
    std.mem.copyBackwards(u8, output[first.len..total], output[0..records_bytes]);
    @memcpy(output[0..first.len], first);
    return total;
}

/// The output that sealing `message_bytes` needs at most, from any server that `Session` takes.
pub fn sealed_bytes_max(message_bytes: usize) usize {
    const records = std.math.divCeil(usize, message_bytes, limits.peer_record_bytes_least) catch unreachable;
    return message_bytes + records * constants.record_overhead_bytes + constants.key_update_bytes;
}

const testing = std.testing;

test "a server that asks for short records, or takes TLS with no protocol, is refused" {
    const least = limits.peer_record_bytes_least;
    try testing.expectEqual(null, refusal_of(.request, null, least));
    try testing.expectEqual(null, refusal_of(.direct, constants.protocols[0], least));
    try testing.expectEqual(Alert.no_application_protocol, refusal_of(.direct, null, least));
    try testing.expectEqual(Alert.illegal_parameter, refusal_of(.request, constants.protocols[0], least - 1));
}

test "the record with new keys goes before the records that need them" {
    var output: [8]u8 = undefined;
    @memcpy(output[0..5], "after");
    try testing.expectEqual(8, put_first(&output, 5, "new"));
    try testing.expectEqualStrings("newafter", &output);
    try testing.expectEqual(5, put_first(&output, 5, ""));
    try testing.expectEqualStrings("newaf", output[0..5]);
}

test "each record that a message needs adds its own bytes" {
    const least = limits.peer_record_bytes_least;
    const added = constants.record_overhead_bytes;
    try testing.expectEqual(1 + added + constants.key_update_bytes, sealed_bytes_max(1));
    try testing.expectEqual(least + added + constants.key_update_bytes, sealed_bytes_max(least));
    try testing.expectEqual(least + 1 + 2 * added + constants.key_update_bytes, sealed_bytes_max(least + 1));
}
