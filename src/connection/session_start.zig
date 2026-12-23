//! The start of a session: what the client asks for, and what the server says before its first
//! "ReadyForQuery" (docs/design.md §6). Step 6 adds SCRAM here.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const limits = @import("limits.zig");
const Setting = wire.session.Setting;

pub const Options = struct {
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
    /// The server asks for a login that the program does not allow.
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
    stage: enum { authenticating, greeting, started } = .authenticating,
    protocol_min: u32 = wire.constants.protocol_3_0,
    version: u32 = wire.constants.protocol_3_2,
    refusal: Refusal = .protocol,

    /// Writes the startup message. The caller gives texts with no zero byte, and an output with room.
    pub fn write(self: *SessionStart, writer: *core.Writer, options: *const Options) core.Writer.StringError!void {
        assert(options.user.len > 0);
        assert(options.protocol_min <= self.version);
        self.protocol_min = options.protocol_min;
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

    /// Takes a message that is no error, notice or setting. `true` says that the session has started.
    pub fn receive(self: *SessionStart, message: *const wire.Message, key: *StoredKey) Error!bool {
        switch (self.stage) {
            .authenticating => switch (message.*) {
                .negotiate_protocol_version => |*negotiation| try self.negotiate(negotiation),
                .authentication => |*authentication| {
                    if (authentication.* != .ok) return self.refuse(.authentication);
                    self.stage = .greeting;
                },
                else => return self.refuse(.protocol),
            },
            .greeting => switch (message.*) {
                .backend_key_data => |*data| key.store(data),
                .ready_for_query => |status| {
                    if (status != .idle) return self.refuse(.protocol);
                    self.stage = .started;
                    return true;
                },
                else => return self.refuse(.protocol),
            },
            .started => unreachable,
        }
        return false;
    }

    /// The server speaks an older version. It names no option, because trompa sends none.
    fn negotiate(self: *SessionStart, negotiation: *const wire.session.VersionNegotiation) Error!void {
        const is_older = negotiation.version >= wire.constants.protocol_3_0 and negotiation.version < self.version;
        if (!is_older or negotiation.option_count > 0) return self.refuse(.protocol);
        if (negotiation.version < self.protocol_min) return self.refuse(.version);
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
    var start: SessionStart = .{};
    try start.write(&writer, &.{ .user = "app", .statement_timeout_ms = std.math.maxInt(u32) });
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
    var strict: SessionStart = .{ .protocol_min = wire.constants.protocol_3_2 };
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
