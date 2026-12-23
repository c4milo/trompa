//! The server's side of a login with SCRAM (RFC 5802 §5, and `scram_exchange` in PostgreSQL's source,
//! src/backend/libpq/auth-scram.c). Its hashes are calls of stdx on whole texts, so it shares no code with
//! the client. A test can make it a server that does not know the password.
const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const scram = stdx.crypto.scram;

const Digest = [scram.sha256_len]u8;

pub const Options = struct {
    password: []const u8,
    /// In base64, as the server sends it.
    salt: []const u8 = "c2FsdA==",
    iterations: u32 = constants.login_iterations,
    /// What the server adds to the client's nonce.
    nonce: []const u8 = "of-the-server",
    /// The hash of the server's certificate. The server then offers to bind the login to it.
    end_point: ?[]const u8 = null,
    fault: Fault = .none,

    pub const Fault = enum {
        none,
        /// The server takes the login with no question.
        asks_nothing,
        /// The server says that the login is done before it proves itself.
        proves_nothing,
        /// The server does not know the password, and takes any proof of the client.
        knows_nothing,
        /// The server gives the reason in the last message of SCRAM.
        gives_reason,
        /// The server asks for the password in cleartext.
        asks_cleartext,
    };
};

pub const Error = error{
    /// The client broke the form of the messages.
    Fault,
    /// The client's proof is wrong.
    Password,
};

pub const Login = struct {
    options: Options,
    header: []const u8 = "",
    first: Text = .{},
    server_first: Text = .{},

    /// Takes the client's first message, and gives the server's.
    pub fn answer_first(self: *Login, mechanism: []const u8, message: []const u8) Error![]const u8 {
        self.header = self.find_header(message) orelse return error.Fault;
        const expected = if (self.is_bound()) constants.mechanism_plus else constants.mechanism;
        if (!std.mem.eql(u8, mechanism, expected)) return error.Fault;
        const start = constants.first_start;
        const bare = message[self.header.len..];
        if (!std.mem.startsWith(u8, bare, start) or bare.len < start.len + limits.nonce_bytes_least) return error.Fault;
        self.first.set(&.{bare});
        var digits: [limits.count_digits_max]u8 = undefined;
        const count = std.fmt.bufPrint(&digits, "{d}", .{self.options.iterations}) catch unreachable;
        self.server_first.set(&.{ "r=", bare[start.len..], self.options.nonce, ",s=", self.options.salt, ",i=", count });
        return self.server_first.view();
    }

    /// What the client says of the binding, when the server can accept it.
    fn find_header(self: *const Login, message: []const u8) ?[]const u8 {
        // A client that could bind the login, and heard no offer, was lied to when the server did offer.
        const other = if (self.options.end_point == null) constants.header_not_offered else constants.header_bound;
        for ([_][]const u8{ constants.header_unbound, other }) |header| {
            if (std.mem.startsWith(u8, message, header)) return header;
        }
        return null;
    }

    fn is_bound(self: *const Login) bool {
        return std.mem.eql(u8, self.header, constants.header_bound);
    }

    /// Checks the client's proof, and writes the server's last message to `output`.
    pub fn answer_final(self: *const Login, message: []const u8, output: *Text) Error!void {
        const at = std.mem.lastIndexOf(u8, message, ",p=") orelse return error.Fault;
        try self.check_binding(message[0..at]);
        var signed: Text = .{};
        signed.set(&.{ self.first.view(), ",", self.server_first.view(), ",", message[0..at] });
        const salted = self.salted_password();
        const client_key = hmac(&salted, "Client Key");
        var stored_key: Digest = undefined;
        scram.sha256(&stored_key, &client_key);
        var proof = hmac(&stored_key, signed.view());
        for (&proof, client_key) |*byte, key| byte.* ^= key;
        var proof_text: [scram.base64_len(scram.sha256_len)]u8 = undefined;
        _ = scram.base64_encode(&proof_text, &proof) catch unreachable;
        const is_right = std.mem.eql(u8, message[at + ",p=".len ..], &proof_text);
        if (!is_right and self.options.fault != .knows_nothing) return error.Password;
        const signature = hmac(&hmac(&salted, "Server Key"), signed.view());
        var signature_text: [scram.base64_len(scram.sha256_len)]u8 = undefined;
        _ = scram.base64_encode(&signature_text, &signature) catch unreachable;
        if (self.options.fault == .gives_reason) output.set(&.{"e=other-error"}) else output.set(&.{ "v=", &signature_text });
    }

    /// The client repeats how it binds the login, and the nonce of both sides.
    fn check_binding(self: *const Login, unproved: []const u8) Error!void {
        var input: Text = .{};
        input.set(&.{ self.header, if (self.is_bound()) self.options.end_point.? else "" });
        var binding: [limits.login_text_bytes_max]u8 = undefined;
        const binding_text = scram.base64_encode(&binding, input.view()) catch unreachable;
        const server_first = self.server_first.view();
        const nonce = server_first[0..std.mem.indexOfScalar(u8, server_first, ',').?];
        var expected: Text = .{};
        expected.set(&.{ "c=", binding_text, ",", nonce });
        if (!std.mem.eql(u8, unproved, expected.view())) return error.Fault;
    }

    fn salted_password(self: *const Login) Digest {
        var salt: [limits.login_text_bytes_max]u8 = undefined;
        const password = if (self.options.fault == .knows_nothing) "" else self.options.password;
        var salted: Digest = undefined;
        scram.pbkdf2_hmac_sha256(&salted, &.{
            .password = password,
            .salt = scram.base64_decode(&salt, self.options.salt) catch unreachable,
            .iteration_count = self.options.iterations,
        }) catch unreachable;
        return salted;
    }
};

fn hmac(key: []const u8, message: []const u8) Digest {
    var digest: Digest = undefined;
    scram.hmac_sha256(&digest, &.{ .key = key, .message = message });
    return digest;
}

/// A text that the server keeps or builds.
pub const Text = struct {
    bytes: [limits.login_text_bytes_max]u8 = undefined,
    len: usize = 0,

    fn set(self: *Text, parts: []const []const u8) void {
        var writer: core.Writer = .init(&self.bytes);
        for (parts) |part| writer.put(part) catch unreachable;
        self.len = writer.index;
    }

    pub fn view(self: *const Text) []const u8 {
        return self.bytes[0..self.len];
    }
};
