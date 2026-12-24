//! Logins with a certificate of the client (docs/design.md §10). The server knows one user by its certificate, and asks
//! another one for a password too.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const statements = @import("statements.zig");
const Client = client_module.Client;
const testing = std.testing;

/// The users of tools/check_servers.py.
const by_certificate = "by_certificate";
/// The certificates have this common name, as `clientcert=verify-full` asks.
const by_both = "db.test";
const with_password = "app";

const path_bytes_max = 512;
const file_bytes_max = 32_768;
var certificates_text: [file_bytes_max]u8 = undefined;
var key_text: [file_bytes_max]u8 = undefined;

/// The end of a login that the server refuses: the alert of its TLS, or the error that it sends later.
const Refusal = union(enum) { alert: []const u8, sqlstate: trompa.SqlState };

pub const Checks = struct {
    io: std.Io,
    loop: *rotor.Loop,
    client: *Client,
    /// The configuration of a login with a password.
    config: trompa.Config,
    /// Where the certificates of the tests are.
    directory: []const u8,

    pub fn run(self: *Checks) !void {
        for ([_][]const u8{ "for_a_client", "client_rsa", "client_long" }) |name| {
            try self.log_in(by_certificate, .certificate, name, true);
            try self.log_in(by_both, self.config.auth, name, true);
        }
        try self.expect_refusal(by_certificate, .certificate, "client_expired", .{ .alert = "certificate_expired" });
        try self.expect_refusal(by_certificate, .certificate, "client_impostor", .{ .alert = "decrypt_error" });
        try self.expect_refusal(by_certificate, .trust, null, .{ .sqlstate = .invalid_authorization_specification });
        try self.expect_refusal(by_both, self.config.auth, null, .{ .sqlstate = .invalid_authorization_specification });
        try self.change();
    }

    /// PgBouncer that wants a certificate from each client. It shows none to the server.
    pub fn run_pooled(self: *Checks) !void {
        try self.log_in(with_password, self.config.auth, "for_a_client", false);
        try self.expect_refusal(with_password, self.config.auth, null, .{ .alert = "certificate_required" });
    }

    fn read(self: *const Checks, name: []const u8) !trompa.ClientCertificate {
        var path: [path_bytes_max]u8 = undefined;
        const directory = std.Io.Dir.cwd();
        return .{
            .certificates = try directory.readFile(self.io, try std.fmt.bufPrint(&path, "{s}/{s}.pem", .{ self.directory, name }), &certificates_text),
            .key = try directory.readFile(self.io, try std.fmt.bufPrint(&path, "{s}/{s}.key.pem", .{ self.directory, name }), &key_text),
        };
    }

    fn open(self: *Checks, user: []const u8, auth: trompa.Auth, name: ?[]const u8) !void {
        var config = self.config;
        config.user = user;
        config.auth = auth;
        if (name) |found| config.client_certificate = try self.read(found);
        try self.client.open(self.io, self.loop, &config);
        // The client has copied both.
        @memset(&certificates_text, 0);
        @memset(&key_text, 0);
    }

    fn log_in(self: *Checks, user: []const u8, auth: trompa.Auth, name: []const u8, is_shown: bool) !void {
        errdefer std.debug.print("{s} with {s}\n", .{ user, name });
        try self.open(user, auth, name);
        try self.expect_shown(is_shown);
        try self.cancel();
        try self.client.close();
    }

    /// The server says what it read in the certificate.
    fn expect_shown(self: *Checks, is_shown: bool) !void {
        try testing.expectEqual(is_shown, try self.client.read(statements.ShownCertificate, .{}));
    }

    /// The connection of a cancel shows the certificate too.
    fn cancel(self: *Checks) !void {
        const slow = try self.client.submit_sql("SELECT pg_sleep(20)");
        try self.client.wait(200 * std.time.ns_per_ms);
        try testing.expect(self.client.inner.cancel(slow));
        _ = try self.client.expect_failure(slow, .canceled, .not_committed);
    }

    fn expect_refusal(self: *Checks, user: []const u8, auth: trompa.Auth, name: ?[]const u8, refusal: Refusal) !void {
        errdefer std.debug.print("{s} with {s}\n", .{ user, name orelse "nothing" });
        try self.open(user, auth, name);
        const failure = try self.client.connect_failure();
        errdefer std.debug.print("{any}\n", .{failure});
        switch (refusal) {
            .alert => |alert| {
                try testing.expectEqualStrings(alert, @tagName(failure.tls.?.alert));
                try testing.expect(failure.tls.?.is_from_server);
            },
            .sqlstate => |sqlstate| try testing.expectEqual(sqlstate, failure.server.?.sqlstate),
        }
        try self.client.close();
    }

    /// The program gives another certificate while the client runs.
    fn change(self: *Checks) !void {
        try self.open(by_certificate, .certificate, "client_expired");
        _ = try self.client.connect_failure();
        const right = try self.read("for_a_client");
        try testing.expectError(error.InvalidClientCertificate, self.client.inner.set_client_certificate(.{ .certificates = right.certificates, .key = "" }));
        try self.client.inner.set_client_certificate(right);
        try self.client.wait_for_sessions();
        try self.expect_shown(true);
        try self.client.close();
    }
};
