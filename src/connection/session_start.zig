//! The start of a session: what the client asks for, and what the server says before its first
//! "ReadyForQuery" (docs/design.md §6 and §10).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const limits = @import("limits.zig");
const scram = @import("scram");
const tls = @import("tls");
const Authentication = wire.authentication.Authentication;
const Setting = wire.session.Setting;

/// How the client and the server prove who they are.
pub const Login = union(enum) {
    /// The server takes the user with no question. The program writes this word itself.
    trust,
    /// The memory of one login. The caller keeps it until the session has started or closed.
    scram: *scram.Exchange,
};

/// What carries the messages.
pub const Security = union(enum) {
    /// Everyone on the way can read and change them. The program writes this word itself.
    cleartext,
    /// The caller started the session, and keeps it until the connection has closed.
    tls: *tls.Session,
};

/// Each text stays where it is until the session has started or closed.
pub const Options = struct {
    security: Security,
    login: Login,
    user: []const u8,
    /// Null for the database that has the name of the user.
    database: ?[]const u8 = null,
    application_name: []const u8 = "",
    /// The server ends a statement that takes longer. Zero sets no limit.
    statement_timeout_ms: u32 = 0,
    /// The oldest version of the protocol that the session accepts.
    protocol_min: u32 = wire.constants.protocol_3_0,
};

/// Why a session did not start.
pub const Refusal = enum {
    /// The server broke the protocol.
    protocol,
    /// The server asks for a login that the program does not allow, or it did not prove itself.
    authentication,
    /// The server speaks only a version that the program does not allow.
    version,
};

pub const Error = error{Refused};

/// The server's settings that decide whether a session can serve a program.
pub const Settings = struct {
    is_standby: bool = false,
    is_read_only: bool = false,
    is_utf8: bool = true,

    /// Takes a "ParameterStatus". The server sends one at the start and after each change.
    pub fn set(self: *Settings, setting: *const Setting) void {
        const known = names.get(setting.name) orelse return;
        switch (known) {
            .client_encoding => self.is_utf8 = std.mem.eql(u8, setting.value, "UTF8"),
            .in_hot_standby => self.is_standby = std.mem.eql(u8, setting.value, "on"),
            .default_transaction_read_only => self.is_read_only = std.mem.eql(u8, setting.value, "on"),
        }
    }

    const Known = enum { client_encoding, in_hot_standby, default_transaction_read_only };
    const names = std.StaticStringMap(Known).initComptime(.{
        .{ "client_encoding", .client_encoding },
        .{ "in_hot_standby", .in_hot_standby },
        .{ "default_transaction_read_only", .default_transaction_read_only },
    });
};

/// What a "CancelRequest" must hold to cancel a request of this session.
pub const StoredKey = struct {
    process_id: u32 = 0,
    secret: [wire.limits.cancel_key_bytes_max]u8 = undefined,
    secret_bytes: u16 = 0,

    pub fn store(self: *StoredKey, key: *const wire.session.CancelKey) void {
        assert(key.secret.len <= self.secret.len);
        self.process_id = key.process_id;
        self.secret_bytes = @intCast(key.secret.len);
        @memcpy(self.secret[0..key.secret.len], key.secret);
    }

    /// Null when the server gave none. A request of that session cannot be canceled.
    pub fn view(self: *const StoredKey) ?wire.session.CancelKey {
        if (self.secret_bytes == 0) return null;
        return .{ .process_id = self.process_id, .secret = self.secret[0..self.secret_bytes] };
    }
};

pub const SessionStart = struct {
    /// `challenged`, `deriving`, `proved` and `verified` are the steps of SCRAM (RFC 5802 §5).
    stage: enum { authenticating, challenged, deriving, proved, verified, greeting, started } = .authenticating,
    options: Options = .{ .security = .cleartext, .login = .trust, .user = "" },
    login: Login = .trust,
    /// What the connection is for, when it is no session. The slice stays where it is.
    cancels: ?wire.session.CancelKey = null,
    /// Whether the first message waits for room in the output.
    is_startup_due: bool = false,
    /// A message of the login that waits too.
    due: ?Due = null,
    version: u32 = wire.constants.protocol_3_2,
    refusal: Refusal = .protocol,

    const Due = struct { mechanism: ?scram.Mechanism, data: []const u8 };

    pub fn init(options: *const Options) SessionStart {
        const self: SessionStart = .{ .options = options.*, .login = options.login };
        assert(options.user.len > 0);
        assert(options.protocol_min <= self.version);
        return self;
    }

    /// Writes the startup message. The caller gives texts with no zero byte, and an output with room.
    pub fn write(self: *const SessionStart, writer: *core.Writer) core.Writer.StringError!void {
        if (self.cancels) |*key| return wire.client.cancel_request(writer, key);
        const options = &self.options;
        var digits: [limits.timeout_digits_max]u8 = undefined;
        const timeout = std.fmt.bufPrint(&digits, "{d}", .{options.statement_timeout_ms}) catch unreachable;
        const settings = [_]Setting{
            .{ .name = "user", .value = options.user },
            .{ .name = "database", .value = options.database orelse options.user },
            .{ .name = "client_encoding", .value = "UTF8" },
            .{ .name = "application_name", .value = options.application_name },
            .{ .name = "statement_timeout", .value = timeout },
        };
        return wire.client.startup(writer, self.version, &settings);
    }

    /// Writes the startup message or the next one of the login, when it waits.
    pub fn write_due(self: *SessionStart, writer: *core.Writer) core.Writer.Error!void {
        if (self.is_startup_due) {
            self.write(writer) catch |err| return no_room(err);
            self.is_startup_due = false;
        }
        const due = self.due orelse return;
        if (due.mechanism) |mechanism| {
            const name = switch (mechanism) {
                .scram_sha_256 => wire.constants.mechanism_scram_sha_256,
                .scram_sha_256_plus => wire.constants.mechanism_scram_sha_256_plus,
            };
            wire.client.sasl_initial_response(writer, name, due.data) catch |err| return no_room(err);
        } else try wire.client.sasl_response(writer, due.data);
        self.due = null;
    }

    /// The texts were checked before, so only the room can be missing.
    fn no_room(err: core.Writer.StringError) core.Writer.Error {
        return switch (err) {
            error.NoSpaceLeft => error.NoSpaceLeft,
            error.ZeroByteInText => unreachable,
        };
    }

    /// Runs one step of the login's keys. The caller calls it while the stage is `deriving`.
    pub fn derive(self: *SessionStart) void {
        assert(self.stage == .deriving);
        const exchange = self.login.scram;
        exchange.advance();
        if (!exchange.is_deriving()) self.prove();
    }

    fn prove(self: *SessionStart) void {
        self.due = .{ .mechanism = null, .data = self.login.scram.write_final() };
        self.stage = .proved;
    }

    /// Lets go of the caller's memory, and leaves no secret in it.
    pub fn forget_login(self: *SessionStart) void {
        if (self.login == .scram) self.login.scram.wipe();
        self.login = .trust;
        self.due = null;
    }

    /// Takes a message that is no error, notice or setting. `true` says that the session has started.
    pub fn receive(self: *SessionStart, message: *const wire.Message, key: *StoredKey) Error!bool {
        switch (self.stage) {
            .authenticating => switch (message.*) {
                .negotiate_protocol_version => |*negotiation| try self.negotiate(negotiation),
                .authentication => |*authentication| try self.authenticate(authentication),
                else => return self.refuse(.protocol),
            },
            .challenged, .proved, .verified => switch (message.*) {
                .authentication => |*authentication| try self.authenticate(authentication),
                else => return self.refuse(.protocol),
            },
            // The server waits for the client's proof.
            .deriving => return self.refuse(.protocol),
            .greeting => switch (message.*) {
                .backend_key_data => |*data| key.store(data),
                .ready_for_query => |status| {
                    if (status != .idle) return self.refuse(.protocol);
                    self.stage = .started;
                    self.forget_login();
                    return true;
                },
                else => return self.refuse(.protocol),
            },
            .started => unreachable,
        }
        return false;
    }

    /// Takes the next message of the login. "AuthenticationOk" ends it only after the server's proof.
    fn authenticate(self: *SessionStart, authentication: *const Authentication) Error!void {
        if (self.login == .trust) {
            if (authentication.* != .ok) return self.refuse(.authentication);
            self.stage = .greeting;
            return;
        }
        const expected: @FieldType(SessionStart, "stage") = switch (authentication.*) {
            .sasl => .authenticating,
            .sasl_continue => .challenged,
            .sasl_final => .proved,
            .ok => .verified,
            .unsupported => return self.refuse(.authentication),
        };
        if (self.stage != expected) return self.refuse(if (authentication.* == .ok) .authentication else .protocol);
        self.log_in(self.login.scram, authentication) catch |err| return self.refuse(switch (err) {
            error.Malformed => .protocol,
            error.Refused => .authentication,
        });
    }

    fn log_in(self: *SessionStart, exchange: *scram.Exchange, authentication: *const Authentication) scram.Error!void {
        switch (authentication.*) {
            .sasl => |*offer| {
                const mechanism = try exchange.choose(.{ .plain = offer.scram_sha_256, .plus = offer.scram_sha_256_plus });
                self.due = .{ .mechanism = mechanism, .data = exchange.write_first() };
                self.stage = .challenged;
            },
            .sasl_continue => |data| {
                try exchange.take_first(data);
                if (exchange.is_deriving()) self.stage = .deriving else self.prove();
            },
            .sasl_final => |data| {
                try exchange.take_final(data);
                self.stage = .verified;
            },
            .ok => self.stage = .greeting,
            .unsupported => unreachable,
        }
    }

    /// The server speaks an older version. It names no option, because trompa sends none.
    fn negotiate(self: *SessionStart, negotiation: *const wire.session.VersionNegotiation) Error!void {
        const is_older = negotiation.version >= wire.constants.protocol_3_0 and negotiation.version < self.version;
        if (!is_older or negotiation.option_count > 0) return self.refuse(.protocol);
        if (negotiation.version < self.options.protocol_min) return self.refuse(.version);
        self.version = negotiation.version;
    }

    fn refuse(self: *SessionStart, refusal: Refusal) Error {
        self.refusal = refusal;
        return error.Refused;
    }
};

// Tests.

const testing = std.testing;
const longest_bytes: usize = 256;

fn receive_all(start: *SessionStart, messages: []const wire.Message) Error!bool {
    var key: StoredKey = .{};
    for (messages) |*message| {
        if (try start.receive(message, &key)) return true;
    }
    return false;
}

const ready: wire.Message = .{ .ready_for_query = .idle };
const login: wire.Message = .{ .authentication = .ok };

fn negotiation_of(version: u32, option_count: u32) wire.Message {
    return .{ .negotiate_protocol_version = .{ .version = version, .option_count = option_count } };
}

test "the startup message asks for version 3.2, the user, UTF-8 and the timeout" {
    var buffer: [longest_bytes]u8 = undefined;
    var writer: core.Writer = .init(&buffer);
    const start: SessionStart = .init(&.{ .security = .cleartext, .login = .trust, .user = "app", .statement_timeout_ms = std.math.maxInt(u32) });
    try start.write(&writer);
    const expected = "\x00\x00\x00\x63\x00\x03\x00\x02user\x00app\x00database\x00app\x00client_encoding\x00UTF8\x00" ++
        "application_name\x00\x00statement_timeout\x004294967295\x00\x00";
    try testing.expectEqualStrings(expected, writer.written());
}

test "a session starts at the version that the server speaks" {
    var start: SessionStart = .{};
    try testing.expect(try receive_all(&start, &.{ login, ready }));
    try testing.expectEqual(wire.constants.protocol_3_2, start.version);
    start = .{};
    try testing.expect(try receive_all(&start, &.{ negotiation_of(wire.constants.protocol_3_0, 0), login, ready }));
    try testing.expectEqual(wire.constants.protocol_3_0, start.version);
}

test "each wrong start is refused, and says why" {
    const Case = struct { refusal: Refusal, messages: []const wire.Message };
    const cases = [_]Case{
        .{ .refusal = .protocol, .messages = &.{ready} },
        .{ .refusal = .protocol, .messages = &.{ login, login } },
        .{ .refusal = .protocol, .messages = &.{ login, .{ .ready_for_query = .in_transaction } } },
        .{ .refusal = .protocol, .messages = &.{ login, negotiation_of(wire.constants.protocol_3_0, 0) } },
        .{ .refusal = .protocol, .messages = &.{negotiation_of(wire.constants.protocol_3_0, 1)} },
        .{ .refusal = .protocol, .messages = &.{negotiation_of(wire.constants.protocol_3_2, 0)} },
        .{ .refusal = .protocol, .messages = &.{negotiation_of(wire.constants.protocol_3_0 - 1, 0)} },
        .{ .refusal = .authentication, .messages = &.{.{ .authentication = .{ .unsupported = 5 } }} },
    };
    for (&cases) |*case| {
        var start: SessionStart = .{};
        try testing.expectError(error.Refused, receive_all(&start, case.messages));
        try testing.expectEqual(case.refusal, start.refusal);
    }
    var strict: SessionStart = .init(&.{ .security = .cleartext, .login = .trust, .user = "app", .protocol_min = wire.constants.protocol_3_2 });
    try testing.expectError(error.Refused, receive_all(&strict, &.{negotiation_of(wire.constants.protocol_3_0, 0)}));
    try testing.expectEqual(Refusal.version, strict.refusal);
}

test "a setting changes what the session can serve" {
    var settings: Settings = .{};
    settings.set(&.{ .name = "in_hot_standby", .value = "on" });
    settings.set(&.{ .name = "client_encoding", .value = "LATIN1" });
    settings.set(&.{ .name = "TimeZone", .value = "on" });
    try testing.expect(settings.is_standby and !settings.is_utf8 and !settings.is_read_only);
    settings.set(&.{ .name = "in_hot_standby", .value = "off" });
    settings.set(&.{ .name = "client_encoding", .value = "UTF8" });
    settings.set(&.{ .name = "default_transaction_read_only", .value = "on" });
    try testing.expect(!settings.is_standby and settings.is_utf8 and settings.is_read_only);
}
