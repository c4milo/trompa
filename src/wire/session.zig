//! The messages about the session itself: its version, its cancel key, its settings, its notifications
//! and the state of its transaction (protocol.sgml, "Message Formats").
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const Error = core.Reader.Error;

/// The server's answer to "SSLRequest", one byte and no message (protocol.sgml, "SSL Session
/// Encryption").
pub const TlsReply = enum(u8) {
    accepted = 'S',
    refused = 'N',

    /// An old server answers with an error message. So does an attacker between the two, whose text
    /// must not reach the program. Both are errors here.
    pub fn parse(byte: u8) Error!TlsReply {
        return std.enums.fromInt(TlsReply, byte) orelse error.Malformed;
    }
};

/// "NegotiateProtocolVersion": the server does not know the version or an option that the client sent.
pub const VersionNegotiation = struct {
    /// The newest version that the server speaks, with its major version. The documentation calls it a
    /// minor version, and `SendNegotiateProtocolVersion` in PostgreSQL's source sends both parts.
    version: u32,
    /// The count of options that the server does not know.
    option_count: u32,

    pub fn parse(body: []const u8) Error!VersionNegotiation {
        var reader = core.Reader.init(body);
        const version = try reader.int(u32);
        const option_count = try reader.int(u32);
        try check_options(reader.rest(), option_count);
        return .{ .version = version, .option_count = option_count };
    }
};

/// Fails unless `bytes` holds `count` strings and no more.
pub fn check_options(bytes: []const u8, count: u32) Error!void {
    var reader = core.Reader.init(bytes);
    var left = count;
    // Each string has one byte or more, so the end of the bytes bounds the loop.
    while (left > 0) : (left -= 1) _ = try reader.string();
    try reader.finish();
}

/// "BackendKeyData": what a "CancelRequest" must hold to cancel a query of this session.
pub const CancelKey = struct {
    process_id: u32,
    secret: []const u8,

    pub fn parse(body: []const u8) Error!CancelKey {
        var reader = core.Reader.init(body);
        const process_id = try reader.int(u32);
        const secret = reader.rest();
        if (secret.len < limits.cancel_key_bytes_min) return error.Malformed;
        if (secret.len > limits.cancel_key_bytes_max) return error.Malformed;
        return .{ .process_id = process_id, .secret = secret };
    }
};

/// "ParameterStatus": the value of a setting, at the start and after each change.
pub const Setting = struct {
    name: []const u8,
    value: []const u8,

    pub fn parse(body: []const u8) Error!Setting {
        var reader = core.Reader.init(body);
        const name = try reader.string();
        const value = try reader.string();
        try reader.finish();
        return .{ .name = name, .value = value };
    }
};

/// "NotificationResponse": a NOTIFY on a channel that this session listens to.
pub const Notification = struct {
    process_id: u32,
    channel: []const u8,
    payload: []const u8,

    pub fn parse(body: []const u8) Error!Notification {
        var reader = core.Reader.init(body);
        const process_id = try reader.int(u32);
        const channel = try reader.string();
        const payload = try reader.string();
        try reader.finish();
        return .{ .process_id = process_id, .channel = channel, .payload = payload };
    }
};

/// "ReadyForQuery": the server waits for the next request.
pub const TransactionStatus = enum(u8) {
    idle = 'I',
    in_transaction = 'T',
    /// A statement failed. The server refuses each statement until the transaction ends.
    failed = 'E',

    pub fn parse(body: []const u8) Error!TransactionStatus {
        var reader = core.Reader.init(body);
        const status = std.enums.fromInt(TransactionStatus, try reader.int(u8)) orelse return error.Malformed;
        try reader.finish();
        return status;
    }
};

// Tests.

const testing = std.testing;

test "the answer to a TLS request is one of two bytes" {
    try testing.expectEqual(TlsReply.accepted, try TlsReply.parse('S'));
    try testing.expectEqual(TlsReply.refused, try TlsReply.parse('N'));
    try testing.expectError(error.Malformed, TlsReply.parse('E'));
    try testing.expectError(error.Malformed, TlsReply.parse(0));
}

test "a negotiation holds each option that it counts" {
    const none = try VersionNegotiation.parse("\x00\x03\x00\x00\x00\x00\x00\x00");
    try testing.expectEqual(constants.protocol_3_0, none.version);
    try testing.expectEqual(@as(u32, 0), none.option_count);
    const bodies = [_][]const u8{
        "\x00\x03\x00\x00\x00\x00\x00\x01",
        "\x00\x03\x00\x00\x00\x00\x00\x01_pq_.a",
        "\x00\x03\x00\x00\x00\x00\x00\x00_pq_.a\x00",
        "\x00\x03\x00\x00\xff\xff\xff\xff_pq_.a\x00",
    };
    for (bodies) |body| try testing.expectError(error.Malformed, VersionNegotiation.parse(body));
}

test "a cancel key has 4 to 256 bytes" {
    const process = "\x00\x00\x00\x07";
    const longest = "k" ** limits.cancel_key_bytes_max;
    const key = try CancelKey.parse(process ++ longest);
    try testing.expectEqual(@as(u32, 7), key.process_id);
    try testing.expectEqualStrings(longest, key.secret);
    try testing.expectEqualStrings("abcd", (try CancelKey.parse(process ++ "abcd")).secret);
    try testing.expectError(error.Malformed, CancelKey.parse(process ++ "abc"));
    try testing.expectError(error.Malformed, CancelKey.parse(process ++ longest ++ "k"));
}

test "a message with a byte after its fields is malformed" {
    try testing.expectError(error.Malformed, Setting.parse("a\x00b\x00c"));
    try testing.expectError(error.Malformed, Notification.parse("\x00\x00\x00\x07a\x00b\x00c"));
    try testing.expectError(error.Malformed, TransactionStatus.parse("II"));
}

test "a status that the protocol does not name is malformed" {
    try testing.expectError(error.Malformed, TransactionStatus.parse("X"));
    try testing.expectError(error.Malformed, TransactionStatus.parse(""));
}
