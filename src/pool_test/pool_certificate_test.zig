//! A pool whose servers ask for a certificate, and a program that changes it (docs/design.md §10, "A certificate of the
//! client").
const std = @import("std");
const testing = std.testing;
const certificate_fixtures = @import("connection_test").certificate_fixtures;
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const pool_bench = @import("pool_bench.zig");
const tls = @import("tls");
const Trusted = @import("trusted.zig").Trusted;
const Bench = pool_bench.Bench(options);
const expect_wiped = certificate_fixtures.expect_wiped;
const second_ns = fixtures.second_ns;
const shown = certificate_fixtures.shown;

/// One connection, with an output that holds the longest certificate.
const options: pool_module.Options = sizes: {
    var found = fixtures.small;
    found.output_bytes = limits.certificate_output_bytes_max;
    break :sizes found;
};

/// The configuration of a pool that shows `name`, and that has no password.
fn configure(trusted: *const Trusted, name: sim.certificates.Name) pool_module.Config {
    var config = fixtures.config;
    trusted.configure(&config);
    config.auth = .certificate;
    config.client_certificate = shown(name);
    return config;
}

/// Makes each server ask for a certificate in the handshake, as a PgBouncer does, and take no password.
fn serve(trusted: *Trusted, bench: *Bench) void {
    trusted.serve(&bench.network);
    bench.network.tls.?.options.clients = .{ .anchors = &trusted.anchors, .is_required = true };
    for (&bench.network.hosts) |*host| {
        host.options.login = null;
        host.options.needs_client_certificate = true;
    }
}

test "each session and each cancel shows the certificate" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    for ([_]sim.certificates.Name{ .for_a_client, .client_rsa, .client_long }) |name| {
        errdefer std.debug.print("{t}\n", .{name});
        var bench: Bench = undefined;
        try bench.init(&configure(&trusted, name));
        // Both texts of the program can go.
        try testing.expect(bench.pool.internal.state.config.client_certificate == null);
        serve(&trusted, &bench);
        const slow = try bench.submit(fixtures.InsertSlow, .{ .id = 1 }, second_ns);
        try bench.run_for(2 * second_ns);
        try bench.expect_finals(&.{.{ .handle = slow, .cause = .deadline, .outcome = .not_committed }});
        try testing.expectEqual(1, bench.network.cancels);
        try testing.expectEqual(1, bench.pool.status().idle);
        try testing.expectEqual(2, bench.sessions_started());
        try bench.finish(0);
        for (&bench.pool.internal.identities) |*identity| try expect_wiped(identity);
    }
}

test "a new certificate takes the place of one that has expired, and the sessions go on" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var bench: Bench = undefined;
    try bench.init(&configure(&trusted, .client_expired));
    serve(&trusted, &bench);
    try bench.run_for(second_ns);
    const failure = bench.pool.status().last_failure.?;
    try testing.expect(failure.cause == .tls and failure.tls.?.alert == .certificate_expired and failure.tls.?.is_from_server);
    // The one that does not work stays when the new one is wrong.
    try testing.expectError(error.InvalidClientCertificate, bench.pool.set_client_certificate(.{ .certificates = shown(.client_rsa).certificates, .key = shown(.for_a_client).key }));
    try bench.run_for(second_ns);
    try testing.expectEqual(0, bench.pool.status().idle);
    try bench.pool.set_client_certificate(shown(.for_a_client));
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    const started = bench.sessions_started();
    try bench.pool.set_client_certificate(shown(.client_rsa));
    try bench.run_for(second_ns);
    try testing.expectEqual(started, bench.sessions_started());
    // The key that no handshake reads is gone.
    try expect_wiped(&bench.pool.internal.identities[1]);
    bench.network.session_of(bench.network.last_process_id).crash();
    try bench.run_for(2 * second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    try testing.expect(bench.sessions_started() > started);
    try bench.finish(0);
    // A pool that has closed keeps no key.
    try bench.pool.set_client_certificate(shown(.for_a_client));
    for (&bench.pool.internal.identities) |*identity| try expect_wiped(identity);
}

test "a handshake keeps its certificate until it is over" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var bench: Bench = undefined;
    try bench.init(&configure(&trusted, .for_a_client));
    serve(&trusted, &bench);
    // The server takes the connection and says nothing, so the handshake reads the first certificate for a while.
    bench.network.hosts[0].kind = .mute;
    try bench.run_for(0);
    try bench.pool.set_client_certificate(shown(.client_rsa));
    try testing.expect(bench.pool.internal.identities[0].kind == .ecdsa_p256);
    try testing.expectError(error.HandshakeRunning, bench.pool.set_client_certificate(shown(.for_a_client)));
    bench.network.hosts[0].kind = .up;
    // The next one starts with the certificate that the program gave last.
    try bench.run_for(fixtures.config.startup_ns + second_ns);
    try testing.expectEqual(1, bench.pool.status().idle);
    // The key that the first handshake read is gone, though no other certificate came since then.
    try expect_wiped(&bench.pool.internal.identities[0]);
    try bench.pool.set_client_certificate(shown(.for_a_client));
    try testing.expect(bench.pool.internal.identities[0].kind == .ecdsa_p256);
    try expect_wiped(&bench.pool.internal.identities[1]);
    try bench.finish(0);
}

test "a pool whose output has no space for a certificate does not start" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var small: pool_bench.Bench(fixtures.small) = undefined;
    const config = configure(&trusted, .for_a_client);
    try testing.expectError(error.TextsTooLong, small.init(&config));
    for (&small.pool.internal.identities) |*identity| try expect_wiped(identity);
}

test "a certificate that cannot work fails before the first connection" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    var bench: Bench = undefined;
    var config = configure(&trusted, .for_a_client);
    config.client_certificate.?.key = "";
    try testing.expectError(error.InvalidClientCertificate, bench.init(&config));
    config.auth = .trust;
    config.client_certificate = null;
    try bench.init(&config);
    try testing.expectError(error.NoClientCertificate, bench.pool.set_client_certificate(shown(.for_a_client)));
}
