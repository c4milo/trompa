//! Logins whose password or token the program gives when the client asks for it (docs/design.md §10). The server has a
//! user for each kind of login.
const std = @import("std");
const stdx = @import("stdx");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const client_module = @import("client.zig");
const Client = client_module.Client;
const testing = std.testing;

/// The kinds of logins, each with the name of its user.
pub const Kind = enum { asked_password, clear_text, bearer };

const Secret = struct {
    auth: trompa.Auth,
    right: []const u8,
    wrong: []const u8,
    /// What the server says of a wrong one.
    refusal: trompa.SqlState,
};

const sql_bytes_max = 256;
const token_bytes_max = (trompa.PoolOptions{}).token_bytes;
const valid_for: std.Io.Duration = .fromSeconds(2);

fn secret_of(kind: Kind) Secret {
    return switch (kind) {
        .asked_password => .{ .auth = .{ .scram = .{ .password = null } }, .right = "pencil", .wrong = "crayon", .refusal = .invalid_password },
        .clear_text => .{ .auth = .{ .token = .{ .form = .password_in_clear_text } }, .right = "pencil", .wrong = "crayon", .refusal = .invalid_password },
        // The longest token that a client takes, by its default.
        .bearer => .{ .auth = .{ .token = .{ .form = .oauth } }, .right = "good" ++ "a" ** (token_bytes_max - "good".len), .wrong = "bad", .refusal = .invalid_authorization_specification },
    };
}

pub fn configure(config: *trompa.Config, kind: Kind) void {
    config.user = @tagName(kind);
    config.auth = secret_of(kind).auth;
}

pub fn run(client: *Client, kind: Kind) !void {
    const secret = secret_of(kind);
    try expect_wanted(client);
    try give(client, kind, secret.wrong, .{});
    try expect_wanted(client);
    const status = client.inner.status();
    try testing.expectEqual(secret.refusal, status.last_failure.?.server.?.sqlstate);
    try testing.expectEqual(kind == .bearer, status.token_demand != null);
    if (status.token_demand) |demand| try check_demand(demand);

    try give(client, kind, secret.right, .{ .valid_for = valid_for });
    try client.wait_for_sessions();
    // The time of a token ends no session. The next login needs another one.
    try client.wait(@intCast(valid_for.nanoseconds));
    try client.wait_for_sessions();
    if (kind == .asked_password) try change_password(client, "charcoal");
    try end_session(client);
    try expect_wanted(client);
    try give(client, kind, if (kind == .asked_password) "charcoal" else secret.right, .{});
    try client.wait_for_sessions();
    try end_session(client);
    try client.wait_for_sessions();
}

/// Gives the server what it stores, and not the password.
fn change_password(client: *Client, password: []const u8) !void {
    const stored_password = trompa.stored_password;
    const random: std.Random.IoSource = .{ .io = client.io };
    const crypto = stdx.crypto.init(stdx.platform.CpuFeatures.detect(), random.interface());
    var salt: stored_password.Salt = undefined;
    try client.io.randomSecure(&salt);
    var text: [stored_password.text_bytes_max]u8 = undefined;
    const stored = try stored_password.write(crypto, &text, password, .{ .salt = &salt });
    var sql: [sql_bytes_max]u8 = undefined;
    try client.execute(try std.fmt.bufPrint(&sql, "ALTER ROLE asked_password PASSWORD '{s}'", .{stored}));
}

fn give(client: *Client, kind: Kind, text: []const u8, options: trompa_rotor.TokenOptions) !void {
    if (kind == .asked_password) try client.inner.set_password(text) else try client.inner.set_token(text, options);
}

fn expect_wanted(client: *Client) !void {
    const event = try client.next();
    try testing.expect(event.kind == .credential_wanted);
    try testing.expect(client.inner.status().wants_credential);
}

/// The server says what tools/check_servers.py wrote in its pg_hba.conf.
fn check_demand(demand: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{demand});
    try testing.expect(std.mem.indexOf(u8, demand, "https://issuer.example/.well-known/openid-configuration") != null);
    try testing.expect(std.mem.indexOf(u8, demand, "read_items") != null);
}

fn end_session(client: *Client) !void {
    _ = try client.end_of(try client.submit_sql("SELECT pg_terminate_backend(pg_backend_pid())::text AS value"));
}
