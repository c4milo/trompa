//! A client shows its certificate to a server that asks for one, and to no other (docs/design.md §10, "A certificate of
//! the client").
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const link_module = @import("connection_link.zig");
const certificate_fixtures = @import("certificate_fixtures.zig");
const expect_every_byte = @import("connection_every_byte_test.zig").expect_every_byte;
const expect_wiped = certificate_fixtures.expect_wiped;
const fixtures = @import("fixtures.zig");
const sim = @import("sim");
const test_crypto = @import("test_crypto.zig");
const tls = @import("tls");
const wire = @import("wire");
const certificates = sim.certificates;
const Fixture = @import("tls_fixtures.zig").Fixture;
const Link = link_module.Link;
const shown = certificate_fixtures.shown;

const scenario = &fixtures.scenarios[0];

/// A login, and how the server ends it when it takes none.
const Case = struct {
    asks: enum { nothing, politely, strictly } = .politely,
    needs: bool = true,
    name: ?certificates.Name,
    alert: ?tls.Alert = null,
    sqlstate: ?[]const u8 = null,

    fn check(case: *const Case, link: *const Link) !void {
        try testing.expectEqual(case.alert == null and case.sqlstate == null, link.has_started);
        if (link.has_started) try link.check_claims();
        try testing.expectEqual(link.has_started and case.name != null and case.asks != .nothing, link.server.has_client_certificate);
        const failure: ?tls.Failure = if (case.alert) |alert| .{ .alert = alert, .is_from_server = true } else null;
        try testing.expectEqual(failure, link.tls_failure);
        if (case.sqlstate) |code| try testing.expectEqualStrings(code, &link.closed_by.?.to_text());
    }
};

test "a client logs in with its certificate, and the server says why it refuses one" {
    const cases = [_]Case{
        .{ .name = .for_a_client },
        .{ .name = .client_rsa },
        .{ .name = .for_a_client, .asks = .strictly },
        .{ .name = null, .needs = false },
        .{ .name = .for_a_client, .asks = .nothing, .needs = false },
        .{ .name = null, .sqlstate = "28000" },
        .{ .name = .for_a_client, .asks = .nothing, .sqlstate = "28000" },
        .{ .name = null, .asks = .strictly, .alert = .certificate_required },
        .{ .name = .client_expired, .alert = .certificate_expired },
        .{ .name = .client_impostor, .alert = .unknown_ca },
        // The certificate of a server is not for a client.
        .{ .name = .good, .alert = .unsupported_certificate },
    };
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var identity: tls.Identity = .{};
    for (&cases) |*case| {
        errdefer std.debug.print("{any}\n", .{case.*});
        var options = fixture.options();
        if (case.asks != .nothing) options.server.clients = .{ .anchors = &fixture.anchors, .is_required = case.asks == .strictly };
        if (case.name) |name| {
            try identity.read(test_crypto.context(), &shown(name));
            options.identity = &identity;
        }
        for ([_]bool{ false, true }) |is_sent_late| {
            var link: Link = undefined;
            try link.run(scenario, &.{ .tls = options, .is_sent_late = is_sent_late, .server = .{ .needs_client_certificate = case.needs } });
            try case.check(&link);
        }
    }
}

test "a login with a certificate that is cut or ended at each byte says nothing false" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    const options: link_module.Options = .{ .tls = try fixture.options_with_certificate(.for_a_client) };
    inline for (.{ .to_server, .to_client }) |direction| try expect_every_byte(scenario, direction, &options);
}

test "the most certificates of the most bytes log in, and more are refused" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    const options = try fixture.options_with_certificate(.client_long);
    const chain = fixture.client.chain.certs;
    var bytes: usize = 0;
    for (chain) |certificate| bytes += certificate.len;
    try testing.expectEqual(tls.limits.client_certificates_max, chain.len);
    try testing.expectEqual(tls.limits.client_certificates_bytes_max, bytes);
    var link: Link = undefined;
    try link.run(scenario, &.{ .tls = options });
    try testing.expect(link.has_started and link.options.to_server.delivered > bytes);
    const long = shown(.client_long);
    // One more certificate, and then as many of them with more bytes.
    const first = long.certificates[0 .. std.mem.indexOf(u8, long.certificates, end).? + end.len];
    const last = long.certificates[std.mem.lastIndexOf(u8, long.certificates, begin).?..];
    const parts = [_][4][]const u8{ .{ long.certificates, certificates.root, "", "" }, .{ first, last, last, last } };
    var text: [2 * certificates.Name.client_long.chain().len]u8 = undefined;
    for (parts) |part| {
        const joined = try std.fmt.bufPrint(&text, "{s}{s}{s}{s}", .{ part[0], part[1], part[2], part[3] });
        try testing.expectError(error.Invalid, fixture.client.read(test_crypto.context(), &.{ .certificates = joined, .key = long.key }));
    }
}

const begin = "-----BEGIN CERTIFICATE-----";
const end = "-----END CERTIFICATE-----\n";

test "a certificate goes with its own key, and an error leaves no key" {
    var identity: tls.Identity = .{};
    const crypto = test_crypto.context();
    const good = shown(.for_a_client);
    try identity.read(crypto, &.{ .certificates = good.certificates, .key = certificates.sec1_key });
    try testing.expect(identity.kind == .ecdsa_p256);
    const faults = [_]tls.ClientCertificate{
        .{ .certificates = good.certificates, .key = certificates.Name.good.key() },
        .{ .certificates = good.certificates, .key = certificates.Name.client_rsa.key() },
        .{ .certificates = certificates.Name.client_rsa.chain(), .key = good.key },
        .{ .certificates = good.certificates, .key = "" },
        .{ .certificates = "", .key = good.key },
        .{ .certificates = good.key, .key = good.key },
        .{ .certificates = certificates.root, .key = good.key },
        // The older form of an RSA key, whose block has another label.
        .{ .certificates = certificates.Name.client_rsa.chain(), .key = certificates.pkcs1_key },
    };
    for (&faults, 0..) |*fault, index| {
        errdefer std.debug.print("the fault {d}\n", .{index});
        try identity.read(crypto, &shown(.client_rsa));
        try testing.expectError(error.Invalid, identity.read(crypto, fault));
        try expect_wiped(&identity);
    }
    for ([_]certificates.Name{ .for_a_client, .client_rsa }) |name| {
        try identity.read(crypto, &shown(name));
        identity.wipe();
        try expect_wiped(&identity);
    }
}

test "a client with a certificate needs an output that holds it" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    const options = try fixture.options_with_certificate(.for_a_client);
    var link: Link = undefined;
    const least = tls.limits.shown_flight_bytes_max + wire.constants.tls_request_bytes;
    // The first message can still be in the output when the server answers it.
    for ([_]bool{ false, true }) |is_sent_late| {
        try link.run_requests(scenario, &.{ .tls = options, .output_bytes = least, .is_sent_late = is_sent_late });
        try testing.expect(link.has_started);
    }
    for ([_]usize{ least - 1, least }) |output_bytes| {
        var client: connection.Connection = .init(&.{ .input = &link.input, .output = link.output[0..output_bytes], .statements = &.{} });
        const opened = client.open(&.{ .security = .{ .tls = &link.session }, .login = .trust, .user = "app" });
        if (output_bytes < least) try testing.expectError(error.NoSpaceLeft, opened) else try opened;
    }
}
