//! A client shows its certificate to a server that asks for one, and to no other (docs/design.md §10, "A certificate of
//! the client").
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const link_module = @import("connection_link.zig");
const limits = @import("limits.zig");
const fixtures = @import("fixtures.zig");
const sim = @import("sim");
const test_crypto = @import("test_crypto.zig");
const tls = @import("tls");
const wire = @import("wire");
const certificates = sim.certificates;
const Fixture = @import("tls_fixtures.zig").Fixture;
const Link = link_module.Link;

const scenario = &fixtures.scenarios[0];

fn shown(name: certificates.Name) tls.ClientCertificate {
    return .{ .certificates = name.chain(), .key = name.key() };
}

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
            options.output_bytes = limits.certificate_output_bytes_max;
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
    var identity: tls.Identity = .{};
    try identity.read(test_crypto.context(), &shown(.for_a_client));
    var whole: Link = undefined;
    var link: Link = undefined;
    var tls_options = fixture.options();
    tls_options.identity = &identity;
    tls_options.output_bytes = limits.certificate_output_bytes_max;
    tls_options.server.clients = .{ .anchors = &fixture.anchors, .is_required = true };
    const options: link_module.Options = .{ .tls = tls_options };
    try whole.run(scenario, &options);
    inline for (.{ "to_server", "to_client" }) |direction| {
        for (0..@field(whole.options, direction).delivered) |at| {
            errdefer std.debug.print("{s}, at the byte {d}\n", .{ direction, at });
            var cut = options;
            @field(cut, direction).cut_at = at;
            try link.run(scenario, &cut);
            try link_module.expect_same(&whole, &link);
        }
    }
}

test "the most certificates of the most bytes log in, and more are refused" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var identity: tls.Identity = .{};
    const crypto = test_crypto.context();
    const long = shown(.client_long);
    try identity.read(crypto, &long);
    var bytes: usize = 0;
    for (identity.chain.certs) |certificate| bytes += certificate.len;
    try testing.expectEqual(tls.limits.client_certificates_max, identity.chain.certs.len);
    try testing.expectEqual(tls.limits.client_certificates_bytes_max, bytes);
    var options = fixture.options();
    options.identity = &identity;
    options.output_bytes = limits.certificate_output_bytes_max;
    options.server.clients = .{ .anchors = &fixture.anchors, .is_required = true };
    var link: Link = undefined;
    try link.run(scenario, &.{ .tls = options });
    try testing.expect(link.has_started and link.options.to_server.delivered > bytes);
    // One more certificate, and then as many of them with more bytes.
    const first = long.certificates[0 .. std.mem.indexOf(u8, long.certificates, end).? + end.len];
    const last = long.certificates[std.mem.lastIndexOf(u8, long.certificates, begin).?..];
    const parts = [_][4][]const u8{ .{ long.certificates, certificates.root, "", "" }, .{ first, last, last, last } };
    var text: [2 * certificates.Name.client_long.chain().len]u8 = undefined;
    for (parts) |part| {
        const joined = try std.fmt.bufPrint(&text, "{s}{s}{s}{s}", .{ part[0], part[1], part[2], part[3] });
        try testing.expectError(error.Invalid, identity.read(crypto, &.{ .certificates = joined, .key = long.key }));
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
        try expect_no_key(&identity);
    }
    for ([_]certificates.Name{ .for_a_client, .client_rsa }) |name| {
        try identity.read(crypto, &shown(name));
        identity.wipe();
        try expect_no_key(&identity);
    }
}

fn expect_no_key(identity: *const tls.Identity) !void {
    try testing.expect(identity.kind == .none);
    try testing.expect(std.mem.allEqual(u8, &identity.ecdsa_p256.private_key, 0) and std.mem.allEqual(u8, &identity.rsa.bytes, 0));
}

test "a client with a certificate needs an output that holds it" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var identity: tls.Identity = .{};
    try identity.read(test_crypto.context(), &shown(.for_a_client));
    var link: Link = undefined;
    var options = fixture.options();
    options.identity = &identity;
    options.server.clients = .{ .anchors = &fixture.anchors, .is_required = true };
    const least = tls.limits.flight_bytes_max + tls.limits.shown_bytes_max + wire.constants.tls_request_bytes;
    options.output_bytes = least;
    // The first message can still be in the output when the server answers it.
    for ([_]bool{ false, true }) |is_sent_late| {
        try link.run_requests(scenario, &.{ .tls = options, .is_sent_late = is_sent_late });
        try testing.expect(link.has_started);
    }
    for ([_]usize{ least - 1, least }) |output_bytes| {
        var client: connection.Connection = .init(&.{ .input = &link.input, .output = link.output[0..output_bytes], .statements = &.{} });
        const opened = client.open(&.{ .security = .{ .tls = &link.session }, .login = .trust, .user = "app" });
        if (output_bytes < least) try testing.expectError(error.NoSpaceLeft, opened) else try opened;
    }
}
