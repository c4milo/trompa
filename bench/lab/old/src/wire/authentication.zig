//! What the server asks of the client before it takes a login (protocol.sgml, "Authentication*").
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const Error = core.Reader.Error;

/// The SASL mechanisms of the server's list that this library can use.
pub const Mechanisms = struct {
    scram_sha_256: bool = false,
    scram_sha_256_plus: bool = false,
    oauthbearer: bool = false,
};

pub const Authentication = union(enum) {
    /// The server takes the login.
    ok,
    /// The server wants the password, or a token in its place, as it is.
    cleartext_password,
    sasl: Mechanisms,
    /// A message of the SASL exchange. The mechanism gives its bytes their meaning.
    sasl_continue: []const u8,
    sasl_final: []const u8,
    /// Another method, such as MD5, by its number in the message.
    unsupported: u32,

    pub fn parse(body: []const u8) Error!Authentication {
        var reader = core.Reader.init(body);
        const kind = try reader.int(u32);
        switch (kind) {
            constants.authentication_ok => {
                try reader.finish();
                return .ok;
            },
            constants.authentication_cleartext_password => {
                try reader.finish();
                return .cleartext_password;
            },
            constants.authentication_sasl => return .{ .sasl = try read_mechanisms(reader.rest()) },
            constants.authentication_sasl_continue => return .{ .sasl_continue = reader.rest() },
            constants.authentication_sasl_final => return .{ .sasl_final = reader.rest() },
            else => return .{ .unsupported = kind },
        }
    }
};

/// Reads the names, up to the empty one that ends the list. A name that is not known is not an error.
pub fn read_mechanisms(bytes: []const u8) Error!Mechanisms {
    var reader = core.Reader.init(bytes);
    var mechanisms: Mechanisms = .{};
    var count: usize = 0;
    while (count <= limits.sasl_mechanisms_max) : (count += 1) {
        const name = try reader.string();
        if (name.len == 0) {
            try reader.finish();
            return mechanisms;
        }
        if (std.mem.eql(u8, name, constants.mechanism_scram_sha_256)) mechanisms.scram_sha_256 = true;
        if (std.mem.eql(u8, name, constants.mechanism_scram_sha_256_plus)) mechanisms.scram_sha_256_plus = true;
        if (std.mem.eql(u8, name, constants.mechanism_oauthbearer)) mechanisms.oauthbearer = true;
    }
    return error.Malformed;
}

// Tests.

const testing = std.testing;

test "a list of mechanisms ends with an empty name and holds no byte after it" {
    const known = try read_mechanisms("SCRAM-SHA-256-PLUS\x00OAUTHBEARER\x00\x00");
    try testing.expect(known.scram_sha_256_plus and !known.scram_sha_256 and known.oauthbearer);
    try testing.expectEqual(Mechanisms{}, try read_mechanisms("OAUTHBEARER-PLUS\x00\x00"));
    try testing.expectEqual(Mechanisms{}, try read_mechanisms("\x00"));
    for ([_][]const u8{ "", "SCRAM-SHA-256", "SCRAM-SHA-256\x00", "SCRAM-SHA-256\x00\x00x" }) |list| {
        try testing.expectError(error.Malformed, read_mechanisms(list));
    }
}

test "a list of mechanisms has a bound" {
    const at_limit = "x\x00" ** limits.sasl_mechanisms_max ++ "\x00";
    try testing.expectEqual(Mechanisms{}, try read_mechanisms(at_limit));
    try testing.expectError(error.Malformed, read_mechanisms("x\x00" ++ at_limit));
}

test "a method that is not SASL keeps its number, whatever its body" {
    const md5 = try Authentication.parse("\x00\x00\x00\x05salt");
    try testing.expectEqual(@as(u32, 5), md5.unsupported);
    try testing.expectError(error.Malformed, Authentication.parse("\x00\x00\x00"));
    try testing.expectError(error.Malformed, Authentication.parse("\x00\x00\x00\x00x"));
}

test "a server that asks for the password itself says nothing more" {
    try testing.expectEqual(.cleartext_password, try Authentication.parse("\x00\x00\x00\x03"));
    try testing.expectError(error.Malformed, Authentication.parse("\x00\x00\x00\x03x"));
}
