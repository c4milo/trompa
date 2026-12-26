//! One login with SCRAM-SHA-256 or SCRAM-SHA-256-PLUS, from the client's side (RFC 5802 §5, RFC 7677). It
//! holds no connection: the caller moves the messages. It ends with a proof that the server knows the
//! password too.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const hmac = @import("hmac.zig");
const keys_module = @import("keys.zig");
const limits = @import("limits.zig");
const server_message = @import("server_message.zig");
const Derivation = keys_module.Derivation;
const Digest = hmac.Digest;
const KeyCache = keys_module.KeyCache;
const Keys = keys_module.Keys;
const scram = stdx.crypto.scram;

pub const Error = error{
    /// The server's message breaks the form of RFC 5802.
    Malformed,
    /// The login must not go on: the server is not the one that knows the password, or it asks for what the
    /// program does not allow.
    Refused,
};

/// What carries the login.
pub const Channel = union(enum) {
    cleartext,
    /// TLS, with the hash of the server's certificate (RFC 5929 §4). Null when the certificate has none.
    tls: ?[]const u8,
};

/// What the client says of the channel at the start of its first message (RFC 5802 §7, "gs2-header").
const Binding = enum {
    /// The client cannot bind the login.
    unbound,
    /// The client can, and the server does not offer it.
    not_offered,
    end_point,

    fn header(self: Binding) []const u8 {
        return switch (self) {
            .unbound => constants.header_unbound,
            .not_offered => constants.header_not_offered,
            .end_point => constants.header_end_point,
        };
    }
};

/// The mechanisms that the server offers.
pub const Offer = struct { plain: bool, plus: bool };

pub const Mechanism = enum { scram_sha_256, scram_sha_256_plus };

pub const Options = struct {
    crypto: stdx.crypto.Context,
    /// The caller checked it with `check_password`. It can change it until the server's first message comes, which is
    /// when the exchange reads it.
    password: *const []const u8,
    /// The keys of earlier logins with the same password.
    cache: *KeyCache,
    /// Whether to refuse a server that does not bind the login to its certificate.
    is_binding_required: bool = false,
    iterations_min: u32 = constants.iterations_min_default,
    iterations_max: u32 = constants.iterations_max_default,
    /// Random bytes for one login. The same bytes twice let an old answer of the server pass again.
    entropy: [constants.entropy_bytes]u8,
};

/// SASLprep changes nothing in printable ASCII, and trompa has no tables for the rest (docs/design.md §16,
/// ruling 4).
pub fn check_password(password: []const u8) error{ PasswordNotAscii, PasswordTooLong }!void {
    if (password.len > limits.password_bytes_max) return error.PasswordTooLong;
    for (password) |byte| {
        if (!std.ascii.isPrint(byte)) return error.PasswordNotAscii;
    }
}

const nonce_bytes: usize = scram.base64_len(constants.entropy_bytes);
const digest_text_bytes: usize = scram.base64_len(constants.digest_bytes);

pub const Exchange = struct {
    options: Options,
    channel: Channel = .cleartext,
    stage: enum { new, challenged, deriving, derived, proved, done } = .new,
    binding: ?Binding = null,
    client_nonce: [nonce_bytes]u8 = undefined,
    /// The server's first message, which both sides sign.
    server_first: [limits.message_bytes_max]u8 = undefined,
    server_first_bytes: usize = 0,
    salt: [limits.salt_bytes_max]u8 = undefined,
    salt_bytes: usize = 0,
    iterations: u32 = 0,
    derivation: Derivation = undefined,
    keys: Keys = undefined,
    server_signature: Digest = undefined,
    output: [limits.client_message_bytes_max]u8 = undefined,

    pub fn init(options: *const Options) Exchange {
        assert(options.iterations_min > 0 and options.iterations_min <= options.iterations_max);
        var self: Exchange = .{ .options = options.* };
        _ = scram.base64_encode(&self.client_nonce, &options.entropy) catch unreachable;
        return self;
    }

    /// The login goes over TLS. `end_point` is the hash of the server's certificate, or null when it has none.
    pub fn bind(self: *Exchange, end_point: ?[]const u8) void {
        assert(self.stage == .new);
        assert(end_point == null or end_point.?.len <= limits.end_point_bytes_max);
        self.channel = .{ .tls = end_point };
    }

    /// Chooses the mechanism that binds the login to the certificate, when both sides can.
    pub fn choose(self: *Exchange, offer: Offer) error{Refused}!Mechanism {
        assert(self.stage == .new);
        const can_bind = switch (self.channel) {
            .cleartext => false,
            .tls => |end_point| end_point != null,
        };
        if (can_bind and offer.plus) {
            self.binding = .end_point;
            return .scram_sha_256_plus;
        }
        if (self.options.is_binding_required or !offer.plain) return error.Refused;
        // A server that did offer the binding then sees that someone removed it, and refuses.
        self.binding = if (can_bind) .not_offered else .unbound;
        return .scram_sha_256;
    }

    /// The client's first message: how it binds the login, and its nonce.
    pub fn write_first(self: *Exchange) []const u8 {
        assert(self.stage == .new);
        self.stage = .challenged;
        return self.write(&.{ self.binding.?.header(), constants.user, "r=", &self.client_nonce });
    }

    /// Takes the server's first message. The keys then need steps, unless the cache has them.
    pub fn take_first(self: *Exchange, message: []const u8) Error!void {
        assert(self.stage == .challenged);
        const first = try server_message.parse_first(message);
        // The server adds its own part to the nonce (RFC 5802 §5.1, attribute "r").
        if (first.nonce.len <= nonce_bytes or !std.mem.startsWith(u8, first.nonce, &self.client_nonce)) return error.Refused;
        const salt = scram.base64_decode(&self.salt, first.salt) catch return error.Malformed;
        if (first.iterations < self.options.iterations_min or first.iterations > self.options.iterations_max) return error.Refused;
        self.salt_bytes = salt.len;
        self.iterations = first.iterations;
        @memcpy(self.server_first[0..message.len], message);
        self.server_first_bytes = message.len;
        if (self.options.cache.find(salt, first.iterations)) |keys| {
            self.keys = keys;
            self.stage = .derived;
        } else {
            const password = self.options.password.*;
            assert(password.len <= limits.password_bytes_max);
            self.derivation = .init(self.options.crypto, password, salt, first.iterations);
            self.stage = .deriving;
        }
    }

    /// Whether `advance` has work.
    pub fn is_deriving(self: *const Exchange) bool {
        return self.stage == .deriving;
    }

    /// Runs one step of the keys, about 0.25 ms.
    pub fn advance(self: *Exchange) void {
        assert(self.stage == .deriving);
        if (!self.derivation.advance()) return;
        self.keys = self.derivation.finish();
        self.stage = .derived;
    }

    /// The client's last message: its proof that it knows the password.
    pub fn write_final(self: *Exchange) []const u8 {
        assert(self.stage == .derived);
        // The parser has checked the message, so the nonce is what follows its name.
        const server_first = self.server_first[0..self.server_first_bytes];
        const nonce = (server_message.parse_first(server_first) catch unreachable).nonce;
        var binding_buffer: [limits.binding_text_bytes_max]u8 = undefined;
        const binding = self.binding_text(&binding_buffer);
        const signed = [_][]const u8{ constants.user, "r=", &self.client_nonce, ",", server_first, ",", "c=", binding, ",r=", nonce };
        self.server_signature = self.keys.server_signature(self.options.crypto, &signed);
        const proof = self.keys.proof(self.options.crypto, &signed);
        var proof_buffer: [digest_text_bytes]u8 = undefined;
        const proof_text = scram.base64_encode(&proof_buffer, &proof) catch unreachable;
        self.stage = .proved;
        return self.write(&.{ "c=", binding, ",r=", nonce, ",p=", proof_text });
    }

    /// "cbind-input" of RFC 5802 §7, in base64: the start of the first message, then the certificate's hash.
    fn binding_text(self: *const Exchange, buffer: *[limits.binding_text_bytes_max]u8) []const u8 {
        var input: [constants.header_end_point.len + limits.end_point_bytes_max]u8 = undefined;
        var writer: core.Writer = .init(&input);
        writer.put(self.binding.?.header()) catch unreachable;
        if (self.binding.? == .end_point) writer.put(self.channel.tls.?) catch unreachable;
        return scram.base64_encode(buffer, writer.written()) catch unreachable;
    }

    /// Takes the server's last message. The login is done only when the server has proved that it knows the
    /// password.
    pub fn take_final(self: *Exchange, message: []const u8) Error!void {
        assert(self.stage == .proved);
        const text = switch (try server_message.parse_final(message)) {
            .signature => |signature| signature,
            .failure => return error.Refused,
        };
        var buffer: [scram.base64_decoded_len_max(digest_text_bytes)]u8 = undefined;
        const signature = scram.base64_decode(&buffer, text) catch return error.Malformed;
        if (!scram.timing_safe_eql(signature, &self.server_signature)) return error.Refused;
        self.options.cache.store(self.salt[0..self.salt_bytes], self.iterations, &self.keys);
        self.wipe();
        self.stage = .done;
    }

    /// Overwrites each secret. The caller does it when a login ends before `take_final`.
    pub fn wipe(self: *Exchange) void {
        hmac.wipe(&self.derivation);
        hmac.wipe(&self.keys);
        hmac.wipe(&self.server_signature);
    }

    /// The parts are as long as their limits at most, and `output` has space for the longest message.
    fn write(self: *Exchange, parts: []const []const u8) []const u8 {
        var writer: core.Writer = .init(&self.output);
        for (parts) |part| writer.put(part) catch unreachable;
        return writer.written();
    }
};
