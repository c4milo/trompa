//! The password or the token that a login shows (docs/design.md §10, "Tokens and passwords that change"). The program
//! gives it before the pool needs it, or when the pool asks for it.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const config = @import("config.zig");
const never = @import("request_slot.zig").never;

pub const PasswordError = error{
    PasswordNotAscii,
    PasswordTooLong,
    /// `Config.auth` is not `scram`.
    LoginTakesNoPassword,
};

pub const TokenError = error{
    /// The token is empty, or it has a character that its form cannot carry.
    InvalidToken,
    /// It is longer than `PoolOptions.token_bytes`.
    TokenTooLong,
    /// `Config.auth` is not `token`.
    LoginTakesNoToken,
};

pub const Credential = struct {
    /// It holds the longest password and the longest token.
    memory: []u8,
    /// What the next login shows, in `memory`. A login that has started reads it when the server asks.
    text: []const u8 = "",
    /// Whether the pool asks the program. It does not when the password is in `Config`, so that one stays for good.
    can_ask: bool = false,
    is_usable: bool = true,
    /// On the clock of `Now.monotonic_ns`.
    valid_until_ns: u64 = never,
    /// Another number for each text. A login remembers the one that it started with.
    generation: u32 = 0,
    ask: enum { none, due, taken } = .none,
    /// What a server said that refused a token.
    demand: connection.TokenDemand = .{},

    pub fn init(memory: []u8, auth: *const config.Auth) Credential {
        var self: Credential = .{ .memory = memory };
        const password = switch (auth.*) {
            .trust, .certificate => return self,
            .scram => |*login| login.password,
            .token => null,
        };
        if (password) |text| {
            self.keep(text, never);
        } else {
            self.can_ask = true;
            self.is_usable = false;
        }
        return self;
    }

    /// The caller has checked the text.
    pub fn keep(self: *Credential, text: []const u8, valid_until_ns: u64) void {
        assert(text.len <= self.memory.len);
        self.wipe();
        @memcpy(self.memory[0..text.len], text);
        self.text = self.memory[0..text.len];
        self.is_usable = true;
        self.valid_until_ns = valid_until_ns;
        self.generation +%= 1;
        self.ask = .none;
        self.demand.count = 0;
    }

    pub fn is_ready(self: *const Credential, now_ns: u64) bool {
        return self.is_usable and now_ns < self.valid_until_ns;
    }

    /// A connection waits for the credential. The program learns of it once.
    pub fn want(self: *Credential) void {
        assert(self.can_ask);
        if (self.ask == .none) self.ask = .due;
    }

    /// The server refused what a login of this generation showed. The text stays, because another login can still read it.
    pub fn refuse(self: *Credential, generation: u32) void {
        if (self.can_ask and generation == self.generation) self.is_usable = false;
    }

    pub fn wipe(self: *Credential) void {
        std.crypto.secureZero(u8, self.memory);
        self.text = "";
    }
};

pub fn check_token(form: config.TokenForm, text: []const u8, bytes_max: usize) TokenError!void {
    const is_valid = switch (form) {
        .oauth => is_bearer_token(text),
        .password_in_clear_text => text.len > 0 and std.mem.indexOfScalar(u8, text, 0) == null,
    };
    if (!is_valid) return error.InvalidToken;
    if (text.len > bytes_max) return error.TokenTooLong;
}

/// `b64token` of RFC 6750 §2.1, which `validate_token_format` of PostgreSQL's auth-oauth.c also asks for.
fn is_bearer_token(text: []const u8) bool {
    const unpadded = std.mem.trimEnd(u8, text, "=");
    for (unpadded) |byte| switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '.', '_', '~', '+', '/' => {},
        else => return false,
    };
    return unpadded.len > 0;
}

// Tests.

const testing = std.testing;

test "a token has the characters that its form can carry" {
    for ([_][]const u8{ "a", "eyJ.eyJ-_~+/9", "YQ==" }) |text| try check_token(.oauth, text, text.len);
    for ([_][]const u8{ "", "=", "a=b", "a b", "a\x01", "a\x00", "é", "a," }) |text| {
        try testing.expectError(error.InvalidToken, check_token(.oauth, text, text.len));
    }
    for ([_][]const u8{ "a b", "é\x01", "=" }) |text| try check_token(.password_in_clear_text, text, text.len);
    for ([_][]const u8{ "", "a\x00b" }) |text| {
        try testing.expectError(error.InvalidToken, check_token(.password_in_clear_text, text, text.len));
    }
    for ([_]config.TokenForm{ .oauth, .password_in_clear_text }) |form| {
        try testing.expectError(error.TokenTooLong, check_token(form, "abc", "abc".len - 1));
    }
}

test "the pool asks once, keeps a credential for its time, and asks again after a refusal" {
    var memory: [8]u8 = undefined;
    var credential: Credential = .init(&memory, &.{ .token = .{ .form = .oauth } });
    try testing.expect(!credential.is_ready(0));
    credential.want();
    try testing.expect(credential.ask == .due);
    credential.ask = .taken;
    credential.want();
    try testing.expect(credential.ask == .taken);
    credential.keep("first", 10);
    try testing.expect(credential.ask == .none and credential.is_ready(9) and !credential.is_ready(10));
    const first = credential.generation;
    credential.keep("second", never);
    // A login with the first one ends late.
    credential.refuse(first);
    try testing.expect(credential.is_ready(10));
    credential.refuse(credential.generation);
    try testing.expect(!credential.is_ready(10));
    try testing.expectEqualStrings("second", credential.text);
    credential.wipe();
    try testing.expect(std.mem.allEqual(u8, &memory, 0));
}

test "a password of the configuration stays when a server refuses it" {
    var memory: [8]u8 = undefined;
    var credential: Credential = .init(&memory, &.{ .scram = .{ .password = "pencil" } });
    credential.refuse(credential.generation);
    try testing.expect(credential.is_ready(0));
    try testing.expectEqualStrings("pencil", credential.text);
    const none: Credential = .init(&memory, &.trust);
    try testing.expect(none.is_ready(0));
    const asked: Credential = .init(&memory, &.{ .scram = .{ .password = null } });
    try testing.expect(!asked.is_ready(0));
}
