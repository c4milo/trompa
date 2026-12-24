//! A connection over TLS does what one in cleartext does, and starts no session with a server that is not the
//! right one.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const link_module = @import("connection_link.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const sim = @import("sim");
const tls = @import("tls");
const tls_fixtures = @import("tls_fixtures.zig");
const certificates = sim.certificates;
const Fixture = tls_fixtures.Fixture;
const Link = link_module.Link;
const Options = link_module.Options;

const scenario = &fixtures.scenarios[0];

test "each scenario comes to the same end over TLS as in cleartext" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var clear: Link = undefined;
    var secure: Link = undefined;
    for (&fixtures.scenarios) |*each| {
        errdefer std.debug.print("{s}\n", .{each.name});
        try clear.run(each, &.{});
        try secure.run(each, &.{ .tls = fixture.options() });
        try testing.expectEqual(clear.closed, secure.closed);
        try testing.expectEqualSlices(link_module.Result, clear.results[0..clear.ended], secure.results[0..secure.ended]);
        try testing.expectEqual(clear.database.committed, secure.database.committed);
        try secure.check_claims();
    }
}

test "a certificate starts a session only when it is right in each way" {
    const Case = struct {
        name: certificates.Name,
        profile: tls.Profile = .web,
        host: []const u8 = certificates.host,
        at: u64 = certificates.valid_at,
        alert: ?tls.Alert = null,
    };
    const cases = [_]Case{
        .{ .name = .good },
        .{ .name = .good_rsa },
        .{ .name = .good_intermediate },
        .{ .name = .good, .at = certificates.valid_from },
        .{ .name = .good, .at = certificates.valid_until },
        .{ .name = .good, .host = "DB.Test" },
        .{ .name = .good_wildcard, .host = "a.db.test" },
        .{ .name = .private, .profile = .private },
        .{ .name = .good, .profile = .private },
        .{ .name = .good, .at = certificates.valid_from - 1, .alert = .certificate_expired },
        .{ .name = .good, .at = certificates.valid_until + 1, .alert = .certificate_expired },
        .{ .name = .expired, .alert = .certificate_expired },
        .{ .name = .good, .host = "other.test", .alert = .bad_certificate },
        .{ .name = .good, .host = "a.db.test", .alert = .bad_certificate },
        .{ .name = .good_wildcard, .alert = .bad_certificate },
        .{ .name = .good_wildcard, .host = "a.b.db.test", .alert = .bad_certificate },
        .{ .name = .other_name, .alert = .bad_certificate },
        .{ .name = .address, .alert = .bad_certificate },
        .{ .name = .private, .alert = .unsupported_certificate },
        .{ .name = .no_intermediate, .alert = .unknown_ca },
        .{ .name = .impostor, .alert = .unknown_ca },
        .{ .name = .impostor, .profile = .private, .alert = .unknown_ca },
        .{ .name = .self_signed, .alert = .unsupported_certificate },
        .{ .name = .self_signed, .profile = .private, .alert = .unknown_ca },
        .{ .name = .signed_by_server, .alert = .unsupported_certificate },
        .{ .name = .signed_by_server, .profile = .private, .alert = .unsupported_certificate },
        .{ .name = .for_a_client, .alert = .unsupported_certificate },
        .{ .name = .for_a_client, .profile = .private, .alert = .unsupported_certificate },
    };
    for (&cases) |*case| {
        errdefer std.debug.print("{t}, {t}, for {s} at {d}\n", .{ case.name, case.profile, case.host, case.at });
        var fixture: Fixture = undefined;
        try fixture.load(case.name, case.profile);
        var options = fixture.options();
        options.trust.verify.server_name = case.host;
        options.unix_seconds = case.at;
        var link: Link = undefined;
        try link.run(scenario, &.{ .tls = options });
        const alert = if (link.tls_failure) |failure| failure.alert else null;
        try testing.expectEqual(case.alert, alert);
        try testing.expectEqual(case.alert == null, link.has_started);
        // The server hears why, and it never gets the name of the user.
        try testing.expectEqual(case.alert, link.tls_server.session.alert_received());
        try testing.expectEqual(case.alert != null, link.server.input_bytes == 0);
    }
}

test "a pinned key is enough, or it comes on top of the other checks" {
    const other: [1]tls.Pin = .{@splat(7)};
    const Case = struct { name: certificates.Name, is_verified: bool, is_other: bool, starts: bool };
    const cases = [_]Case{
        .{ .name = .good, .is_verified = false, .is_other = false, .starts = true },
        .{ .name = .good, .is_verified = false, .is_other = true, .starts = false },
        .{ .name = .good, .is_verified = true, .is_other = false, .starts = true },
        .{ .name = .good, .is_verified = true, .is_other = true, .starts = false },
        .{ .name = .self_signed, .is_verified = false, .is_other = false, .starts = false },
    };
    for (&cases) |*case| {
        errdefer std.debug.print("{any}\n", .{case.*});
        var fixture: Fixture = undefined;
        try fixture.load(case.name, .web);
        const pins = if (case.is_other) &other else &fixture.pins;
        var options = fixture.options();
        if (case.is_verified) options.trust.verify.pins = pins else options.trust = .{ .pins = .{ .pins = pins } };
        var link: Link = undefined;
        try link.run(scenario, &.{ .tls = options });
        try testing.expectEqual(case.starts, link.has_started);
        if (!case.starts) try testing.expectEqual(connection.CloseCause.tls, link.closed);
    }
}

test "a session starts with each kind of server, and direct TLS needs the name of the protocol" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    for (0..8) |bits| {
        errdefer std.debug.print("the server is {b:0>3}\n", .{bits});
        var options = fixture.options();
        options.server.is_direct = bits & 1 != 0;
        options.server.knows_protocol = bits & 2 != 0;
        // A server that does not have the first group of the client asks it to start again.
        if (bits & 4 != 0) options.server.groups = &.{.secp256r1};
        const starts = !options.server.is_direct or options.server.knows_protocol;
        for ([_]bool{ false, true }) |is_sent_late| {
            var link: Link = undefined;
            try link.run(scenario, &.{ .tls = options, .is_sent_late = is_sent_late });
            try testing.expectEqual(starts, link.has_started);
            if (starts) try link.check_claims() else try testing.expectEqual(tls.Alert.no_application_protocol, link.tls_failure.?.alert);
        }
    }
}

test "a server that does not take TLS gets nothing more, and its text stays unknown" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    const Case = struct { answer: []const u8, cause: connection.CloseCause };
    const cases = [_]Case{
        .{ .answer = "N", .cause = .tls_refused },
        .{ .answer = "\x00", .cause = .tls_refused },
        .{ .answer = "E\x00\x00\x00\x20SFATAL\x00C28P01\x00Mlook here\x00\x00", .cause = .tls_refused },
        // Someone on the way adds bytes before the handshake. They count as records of TLS, and are none.
        .{ .answer = "SR\x00\x00\x00\x08\x00\x00\x00\x00Z\x00\x00\x00\x05I", .cause = .tls },
    };
    for (cases) |case| {
        errdefer std.debug.print("the answer is: {s}\n", .{case.answer});
        var options = fixture.options();
        options.server.answer = case.answer;
        var link: Link = undefined;
        try link.run(scenario, &.{ .tls = options });
        try testing.expectEqual(case.cause, link.closed);
        try testing.expectEqual(null, link.closed_by);
        try testing.expect(!link.has_started and link.server.input_bytes == 0);
    }
}

test "TLS needs an output with room for its first message, and texts that hold no zero byte" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    // This run makes the session that the connections below start with.
    try link.run_requests(scenario, &.{ .tls = fixture.options() });
    const Case = struct { user: []const u8, output_bytes: usize, failure: anyerror };
    const cases = [_]Case{
        .{ .user = "app", .output_bytes = tls.limits.flight_bytes_max, .failure = error.NoSpaceLeft },
        .{ .user = "a" ** 4000, .output_bytes = limits.tls_output_bytes_max, .failure = error.NoSpaceLeft },
        .{ .user = "a\x00b", .output_bytes = limits.tls_output_bytes_max, .failure = error.ZeroByteInText },
    };
    for (cases) |case| {
        var client: connection.Connection = .init(&.{ .input = &link.input, .output = link.output[0..case.output_bytes], .statements = &.{} });
        try testing.expectError(case.failure, client.open(&.{ .security = .{ .tls = &link.session }, .login = .trust, .user = case.user }));
    }
}

test "a login over TLS is bound to the certificate" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    const end_point = fixture.end_point();
    var link: Link = undefined;
    const known: Options.Login = .{ .password = "pencil", .is_binding_required = true };
    try link.run(scenario, &.{ .tls = fixture.options(), .login = known, .server = .{ .login = .{ .password = "pencil", .end_point = &end_point } } });
    try testing.expect(link.has_started and link.is_done());
    try link.check_claims();
    // A server between the two has another certificate, so the real server refuses the login.
    try link.run(scenario, &.{ .tls = fixture.options(), .login = known, .server = .{ .login = .{ .password = "pencil", .end_point = "x" ** 32 } } });
    try testing.expect(!link.has_started and link.closed == .ended);
    // This server offers no binding.
    try link.run(scenario, &.{ .tls = fixture.options(), .login = known, .server = .{ .login = .{ .password = "pencil" } } });
    try testing.expectEqual(connection.CloseCause.authentication, link.closed);
}

test "a connection that closes says so to the server" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    try link.run(scenario, &.{});
    try testing.expect(link.server.has_terminate);
    try link.run(scenario, &.{ .tls = fixture.options() });
    try testing.expect(link.server.has_terminate and link.tls_server.has_end);
}

test "nothing follows bytes that the socket has not taken" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    for ([_]?Options.Tls{ null, fixture.options() }) |secure| {
        try link.run_requests(scenario, &.{ .tls = secure });
        try testing.expect(link.connection.is_idle());
        link.connection.submit(&scenario.requests[0]);
        try testing.expect(link.connection.send_buffer().len > 0);
        link.connection.close(.deadline);
        try testing.expectEqual(0, link.connection.send_buffer().len);
        try testing.expectEqual(.unknown, link.connection.next().?.ended.outcome);
        // The socket can still say what it took and what came.
        link.connection.sent(1);
        link.connection.received(1);
        try testing.expectEqual(.deadline, link.connection.next().?.closed.cause);
    }
}

test "a request that did not go out does not follow the close" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    for ([_]?Options.Tls{ null, fixture.options() }) |secure| {
        try link.run_requests(scenario, &.{ .tls = secure });
        link.connection.submit(&scenario.requests[0]);
        link.connection.close(.deadline);
        // With TLS, the server hears that the stream ends. In cleartext, the end of the stream says so.
        const last = if (secure == null) 0 else tls.constants.alert_bytes;
        try testing.expectEqual(last, link.connection.send_buffer().len);
        try testing.expectEqual(.not_committed, link.connection.next().?.ended.outcome);
    }
}

test "the server's last record ends the session while the stream is open" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    try link.run_requests(scenario, &.{ .tls = fixture.options(), .is_held_open = true });
    link.server.end_session();
    try testing.expect(link.move_to_client());
    try testing.expectEqual(.ended, link.connection.next().?.closed.cause);
    // More bytes can arrive before the program closes the socket.
    link.connection.received(1);
    try testing.expectEqual(null, link.connection.next());
}

test "a session over TLS that is cut or ended at each byte comes to the same end or says nothing false" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var whole: Link = undefined;
    var link: Link = undefined;
    const options: Options = .{ .tls = fixture.options() };
    try whole.run(scenario, &options);
    inline for (.{ "to_server", "to_client" }) |direction| {
        const bytes = @field(whole.options, direction).delivered;
        for (0..bytes) |at| {
            errdefer std.debug.print("{s}, at the byte {d}\n", .{ direction, at });
            var cut = options;
            @field(cut, direction).cut_at = at;
            try link.run(scenario, &cut);
            try link_module.expect_same(&whole, &link);
            @field(cut, direction) = .{ .end_at = at };
            try link.run(scenario, &cut);
            try link.check_claims();
        }
    }
}

test "a byte over TLS that changed on its way ends the session, and gives the program nothing false" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    const options: Options = .{ .tls = fixture.options() };
    try link.run(scenario, &options);
    for (0..link.options.to_client.delivered) |at| {
        errdefer std.debug.print("at the byte {d}\n", .{at});
        var changed = options;
        changed.changes = &.{.{ .at = at, .with = 1 }};
        // A length that grew makes the client wait for bytes that never come.
        link.run(scenario, &changed) catch |err| try testing.expectEqual(error.Stuck, err);
        const closed = link.closed orelse continue;
        try testing.expect(closed == .tls or closed == .tls_refused);
        try link.check_claims();
        for (link.results[0..link.ended]) |result| try testing.expect(result.cause == null or result.cause == .connection);
    }
}
