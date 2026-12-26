//! trompa logs in as the recorded client did, and a server that is not the right one is refused.
const std = @import("std");
const testing = std.testing;
const constants = @import("constants.zig");
const exchange = @import("exchange.zig");
const limits = @import("limits.zig");
const recorded_logins = @import("recorded_logins.zig");
const test_support = @import("test_support.zig");
const Exchange = exchange.Exchange;
const KeyCache = @import("keys.zig").KeyCache;
const Login = recorded_logins.Login;

const example = &recorded_logins.logins[0];
const over_tls = &recorded_logins.logins[1];

fn options_of(login: *const Login, cache: *KeyCache) exchange.Options {
    return .{
        .crypto = test_support.context(),
        .password = &login.password,
        .cache = cache,
        .entropy = login.entropy,
    };
}

fn start(login: *const Login, cache: *KeyCache) Exchange {
    var self: Exchange = .init(&options_of(login, cache));
    if (login.end_point != null) self.bind(login.end_point);
    return self;
}

/// Goes up to the client's proof, and gives the steps that the keys took.
fn prove(self: *Exchange, login: *const Login) !usize {
    const mechanism = try self.choose(.{ .plain = true, .plus = login.end_point != null });
    try testing.expectEqual(login.end_point != null, mechanism == .scram_sha_256_plus);
    try testing.expectEqualStrings(login.client_first, self.write_first());
    try self.take_first(login.server_first);
    var steps: usize = 0;
    while (self.is_deriving()) : (steps += 1) self.advance();
    try testing.expectEqualStrings(login.client_final, self.write_final());
    return steps;
}

test "trompa sends what a server of PostgreSQL accepted, and takes the server's proof" {
    for (&recorded_logins.logins) |*login| {
        errdefer std.debug.print("the login is: {s}\n", .{login.name});
        var cache: KeyCache = .{};
        var first: Exchange = start(login, &cache);
        try testing.expect(try prove(&first, login) > 1);
        try testing.expectEqual(0, cache.iterations);
        try first.take_final(login.server_final);
        // The second login has the keys of the first.
        var second: Exchange = start(login, &cache);
        try testing.expectEqual(0, try prove(&second, login));
        try second.take_final(login.server_final);
    }
}

test "a server without the keys of the password is refused, and its keys are not kept" {
    const wrong = [_]struct { message: []const u8, failure: exchange.Error }{
        .{ .message = over_tls.server_final, .failure = error.Refused },
        .{ .message = "e=other-error", .failure = error.Refused },
        .{ .message = "v=" ++ "A" ** 40, .failure = error.Refused },
        .{ .message = "v=no base64", .failure = error.Malformed },
        .{ .message = "v=" ++ "A" ** 64, .failure = error.Malformed },
        .{ .message = "", .failure = error.Malformed },
    };
    for (wrong) |case| {
        var cache: KeyCache = .{};
        var login: Exchange = .init(&options_of(example, &cache));
        _ = try prove(&login, example);
        try testing.expectError(case.failure, login.take_final(case.message));
        try testing.expectEqual(0, cache.iterations);
    }
}

test "the server's first message must answer this client, within the limits of the program" {
    const nonce = example.client_first["n,,n=,r=".len..];
    const own = "r=" ++ nonce;
    const wrong = [_]struct { message: []const u8, failure: exchange.Error }{
        // The nonce of another login, one with no part of the server, and one that the server cut.
        .{ .message = over_tls.server_first, .failure = error.Refused },
        .{ .message = own ++ ",s=c2FsdA==,i=4096", .failure = error.Refused },
        .{ .message = "r=" ++ nonce[0..10] ++ ",s=c2FsdA==,i=4096", .failure = error.Refused },
        .{ .message = own ++ "x,s=c2FsdA==,i=4095", .failure = error.Refused },
        .{ .message = own ++ "x,s=c2FsdA==,i=100001", .failure = error.Refused },
        .{ .message = own ++ "x,s=c2Fsd,i=4096", .failure = error.Malformed },
        .{ .message = own ++ "x,s=" ++ "AAAA" ** 43 ++ ",i=4096", .failure = error.Malformed },
        .{ .message = own ++ "x,s=c2FsdA==", .failure = error.Malformed },
    };
    for (wrong) |case| {
        var cache: KeyCache = .{};
        var login: Exchange = .init(&options_of(example, &cache));
        _ = try login.choose(.{ .plain = true, .plus = false });
        _ = login.write_first();
        try testing.expectError(case.failure, login.take_first(case.message));
    }
}

test "the login is bound when both sides can, and says so when the server does not offer it" {
    const Case = struct { channel: exchange.Channel, is_required: bool = false, offer: exchange.Offer, header: ?[]const u8 };
    const both: exchange.Offer = .{ .plain = true, .plus = true };
    const plain: exchange.Offer = .{ .plain = true, .plus = false };
    const hash = "h" ** 32;
    const cases = [_]Case{
        .{ .channel = .cleartext, .offer = plain, .header = "n,," },
        .{ .channel = .cleartext, .offer = both, .header = "n,," },
        .{ .channel = .cleartext, .is_required = true, .offer = both, .header = null },
        .{ .channel = .cleartext, .offer = .{ .plain = false, .plus = true }, .header = null },
        .{ .channel = .cleartext, .offer = .{ .plain = false, .plus = false }, .header = null },
        .{ .channel = .{ .tls = hash }, .offer = both, .header = "p=tls-server-end-point,," },
        .{ .channel = .{ .tls = hash }, .offer = plain, .header = "y,," },
        .{ .channel = .{ .tls = hash }, .is_required = true, .offer = both, .header = "p=tls-server-end-point,," },
        .{ .channel = .{ .tls = hash }, .is_required = true, .offer = plain, .header = null },
        .{ .channel = .{ .tls = null }, .offer = both, .header = "n,," },
        .{ .channel = .{ .tls = null }, .is_required = true, .offer = both, .header = null },
    };
    for (cases) |case| {
        var cache: KeyCache = .{};
        var options = options_of(example, &cache);
        options.is_binding_required = case.is_required;
        var login: Exchange = .init(&options);
        if (case.channel == .tls) login.bind(case.channel.tls);
        const header = case.header orelse {
            try testing.expectError(error.Refused, login.choose(case.offer));
            continue;
        };
        _ = try login.choose(case.offer);
        try testing.expect(std.mem.startsWith(u8, login.write_first(), header));
    }
}

test "the longest message of the client has space" {
    var cache: KeyCache = .{};
    var options = options_of(over_tls, &cache);
    options.iterations_min = 1;
    var login: Exchange = .init(&options);
    login.bind("h" ** limits.end_point_bytes_max);
    _ = try login.choose(.{ .plain = true, .plus = true });
    const client_nonce = login.write_first()["p=tls-server-end-point,,n=,r=".len..];
    var buffer: [limits.message_bytes_max]u8 = undefined;
    const padding = "x" ** (limits.nonce_bytes_max - 24);
    try login.take_first(try std.fmt.bufPrint(&buffer, "r={s}{s},s=c2FsdA==,i=1", .{ client_nonce, padding }));
    login.advance();
    try testing.expectEqual(limits.client_message_bytes_max, login.write_final().len);
}

test "a password is printable ASCII, up to its limit" {
    try exchange.check_password("");
    try exchange.check_password(recorded_logins.logins[2].password);
    try exchange.check_password("p" ** limits.password_bytes_max);
    try testing.expectError(error.PasswordTooLong, exchange.check_password("p" ** (limits.password_bytes_max + 1)));
    for ([_][]const u8{ "tab\t", "\x00", "\x7f", "contrase\xc3\xb1a" }) |password| {
        try testing.expectError(error.PasswordNotAscii, exchange.check_password(password));
    }
}

test "no secret is left after a login" {
    var cache: KeyCache = .{};
    var login: Exchange = .init(&options_of(example, &cache));
    _ = try prove(&login, example);
    try login.take_final(example.server_final);
    try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&login.keys), 0));
    try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&login.derivation), 0));
    try testing.expect(!std.mem.allEqual(u8, std.mem.asBytes(&cache.keys), 0));
}
