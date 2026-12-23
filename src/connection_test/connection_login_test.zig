//! A session starts only after a login that both sides prove, wherever the streams are cut or changed.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const link_module = @import("connection_link.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const scram = @import("scram");
const sim = @import("sim");
const test_crypto = @import("test_crypto.zig");
const wire = @import("wire");
const Link = link_module.Link;
const Options = link_module.Options;

const scenario = &fixtures.scenarios[0];
const hash: []const u8 = "h" ** scram.constants.digest_bytes;
const known: Options.Login = .{ .password = "pencil" };
const known_over_tls: Options.Login = .{ .password = "pencil", .channel = .{ .tls = hash } };

fn expect_start(options: *const Options) !void {
    var link: Link = undefined;
    try link.run(scenario, options);
    try testing.expectEqual(null, link.closed);
    try testing.expectEqual(scenario.requests.len, link.ended);
    try link.check_claims();
    // The secrets are gone from the memory of the login.
    try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&link.exchange.keys), 0));
}

test "the simulated server and the connection log in as PostgreSQL and its client did" {
    for (&scram.recorded_logins.logins) |*login| {
        errdefer std.debug.print("the login is: {s}\n", .{login.name});
        const nonce_start = "r=".len + scram.recorded_logins.nonce_bytes;
        var fields = std.mem.splitScalar(u8, login.server_first, ',');
        const nonce = fields.next().?[nonce_start..];
        const salt = fields.next().?["s=".len..];
        const iterations = try std.fmt.parseInt(u32, fields.next().?["i=".len..], 10);
        try expect_start(&.{
            .server = .{ .login = .{ .password = login.password, .salt = salt, .iterations = iterations, .nonce = nonce, .end_point = login.end_point } },
            .login = .{
                .password = login.password,
                .channel = if (login.end_point) |end_point| .{ .tls = end_point } else .cleartext,
                .entropy = login.entropy,
                .iterations_min = 4096,
            },
        });
    }
}

test "a login is bound over TLS, and an output with little room changes nothing" {
    for (0..4) |bits| {
        try expect_start(&.{
            .server = .{ .version_max = sim.constants.protocol_3_0, .login = .{ .password = "pencil", .end_point = hash } },
            .login = known_over_tls,
            .is_sent_late = bits & 1 != 0,
            .output_bytes = if (bits & 2 != 0) longest_message_bytes else limits.output_bytes_max,
        });
    }
}

/// The client's last message of a bound login is the longest that the output holds here.
const longest_message_bytes: usize = 170;

test "a server that proves nothing starts no session, and gets no request" {
    const Case = struct { login: ?Options.Login, server: ?sim.server_login.Options, cause: connection.CloseCause, state: ?core.SqlState = null };
    const cases = [_]Case{
        .{ .login = known, .server = null, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .fault = .asks_nothing }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .fault = .proves_nothing }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .fault = .knows_nothing }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .fault = .gives_reason }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .fault = .asks_cleartext }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .iterations = 100_001 }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "pencil", .salt = "no base64" }, .cause = .protocol },
        .{ .login = known, .server = .{ .password = "pencil", .nonce = "" }, .cause = .authentication },
        .{ .login = known, .server = .{ .password = "crayon" }, .cause = .server, .state = .invalid_password },
        // The program knows no password, and the server asks for one.
        .{ .login = null, .server = .{ .password = "pencil" }, .cause = .authentication },
        // The certificate is not the one that the server has.
        .{ .login = known_over_tls, .server = .{ .password = "pencil", .end_point = "x" ** 32 }, .cause = .ended },
    };
    for (cases, 0..) |case, index| {
        errdefer std.debug.print("the case is: {d}\n", .{index});
        var link: Link = undefined;
        try link.run(scenario, &.{ .login = case.login, .server = .{ .login = case.server } });
        try testing.expectEqual(case.cause, link.closed);
        try testing.expectEqual(case.state, link.closed_by);
        try testing.expect(!link.has_started and link.submitted == 0);
    }
}

test "a login that is cut or ended at each byte starts a whole session or none" {
    const options: Options = .{ .login = known_over_tls, .server = .{ .login = .{ .password = "pencil", .end_point = hash } } };
    var link: Link = undefined;
    try link.run(scenario, &options);
    const to_server = link.options.to_server.delivered;
    const to_client = link.options.to_client.delivered;
    for (0..to_server + 1) |at| {
        var cut = options;
        cut.to_server.cut_at = at;
        try expect_start(&cut);
        cut.to_server = .{ .end_at = at };
        try link.run(scenario, &cut);
        try link.check_claims();
    }
    for (0..to_client + 1) |at| {
        var cut = options;
        cut.to_client.cut_at = at;
        try expect_start(&cut);
        cut.to_client = .{ .end_at = at };
        try link.run(scenario, &cut);
        try link.check_claims();
    }
}

test "a login whose bytes changed on their way starts no session" {
    // SCRAM does not cover the version of the protocol, so this server speaks the one that the client asks for.
    const server: sim.server.Options = .{ .version_max = wire.constants.protocol_3_2, .login = .{ .password = "pencil" } };
    const options: Options = .{ .login = known, .server = server };
    var link: Link = undefined;
    try link.run(scenario, &options);
    try testing.expect(link.has_started and link.server.login_bytes > 0);
    for (0..link.server.login_bytes) |at| {
        for ([_]u8{ 0x01, 0x20, 0x80, 0xff }) |with| {
            var changed = options;
            changed.changes = &.{.{ .at = at, .with = with }};
            // A length that grew makes the client wait for bytes that never come.
            errdefer std.debug.print("the byte is {d}, changed with {x}\n", .{ at, with });
            link.run(scenario, &changed) catch |err| try testing.expectEqual(error.Stuck, err);
            try testing.expect(!link.has_started);
        }
    }
}

const Message = struct { kind: u32, data: []const u8 = "" };

const recorded = &scram.recorded_logins.logins[0];
const offer: Message = .{ .kind = sim.constants.authentication_sasl, .data = "SCRAM-SHA-256\x00\x00" };
const challenge: Message = .{ .kind = sim.constants.authentication_sasl_continue, .data = recorded.server_first };
const proof: Message = .{ .kind = sim.constants.authentication_sasl_final, .data = recorded.server_final };
const taken: Message = .{ .kind = 0 };

/// Gives the messages to a new connection, one after the other, and runs the keys after each of them when
/// `derives` says so. It returns why the connection closed, or null.
fn feed(messages: []const Message, derives: bool) !?connection.CloseCause {
    var input: [limits.login_input_bytes_max]u8 = undefined;
    var output: [limits.output_bytes_max]u8 = undefined;
    var cache: scram.KeyCache = .{};
    var exchange: scram.Exchange = .init(&.{
        .crypto = test_crypto.context(),
        .password = recorded.password,
        .cache = &cache,
        .channel = .cleartext,
        .entropy = recorded.entropy,
    });
    var client: connection.Connection = .init(&.{ .input = &input, .output = &output, .statements = &.{} });
    try client.open(&.{ .login = .{ .scram = &exchange }, .user = "app" });
    for (messages) |*message| {
        var writer: core.Writer = .init(client.receive_buffer());
        try sim.server_message.authentication(&writer, message.kind, message.data);
        client.received(writer.index);
        if (client.next()) |event| return event.closed.cause;
        while (derives and client.is_deriving()) client.derive();
    }
    return null;
}

test "a login takes each message in its place alone" {
    try testing.expectEqual(null, try feed(&.{ offer, challenge, proof, taken }, true));
    const orders = [_]struct { messages: []const Message, cause: connection.CloseCause }{
        .{ .messages = &.{challenge}, .cause = .protocol },
        .{ .messages = &.{proof}, .cause = .protocol },
        .{ .messages = &.{taken}, .cause = .authentication },
        .{ .messages = &.{ offer, offer }, .cause = .protocol },
        .{ .messages = &.{ offer, proof }, .cause = .protocol },
        .{ .messages = &.{ offer, taken }, .cause = .authentication },
        .{ .messages = &.{ offer, challenge, challenge }, .cause = .protocol },
        .{ .messages = &.{ offer, challenge, offer }, .cause = .protocol },
        .{ .messages = &.{ offer, challenge, taken }, .cause = .authentication },
        .{ .messages = &.{ offer, challenge, proof, proof }, .cause = .protocol },
        .{ .messages = &.{ offer, challenge, proof, offer }, .cause = .protocol },
        .{ .messages = &.{ offer, challenge, proof, taken, taken }, .cause = .protocol },
    };
    for (orders, 0..) |order, index| {
        errdefer std.debug.print("the order is: {d}\n", .{index});
        try testing.expectEqual(order.cause, try feed(order.messages, true));
    }
    // The server waits for the client's proof while the client makes its keys.
    for ([_]Message{ challenge, proof, taken }) |message| {
        try testing.expectEqual(.protocol, try feed(&.{ offer, challenge, message }, false));
    }
}
