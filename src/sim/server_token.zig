//! The server's side of a login that shows a token or a password as it is: `CheckBearerToken` and `oauth_exchange` in
//! PostgreSQL's source, src/backend/libpq/auth-oauth.c, and `CheckPasswordAuth` in auth.c.
const std = @import("std");
const client_message = @import("client_message.zig");
const constants = @import("constants.zig");
const run = @import("server_run.zig");
const server_message = @import("server_message.zig");
const Server = @import("server.zig").Server;

pub const Options = struct {
    form: enum { oauth, password },
    /// The token or the password that the server takes.
    text: []const u8,
    /// What the server says to a client whose token it refuses.
    demand: []const u8 = constants.token_demand,
    fault: Fault = .none,

    pub const Fault = enum {
        none,
        /// The server ends the session before it asks, as when no line of its pg_hba.conf has the user.
        refuses_first,
        /// The server takes the login with no question.
        asks_nothing,
        /// The server asks for the token again when it has it.
        asks_twice,
        /// The server takes the login after it refused the token.
        takes_refused,
    };
};

pub fn ask(server: *Server, options: *const Options) void {
    if (options.fault == .asks_nothing) return server.greet();
    if (options.fault == .refuses_first) return run.fail(server, &.{ .severity = .fatal, .code = "28000", .message = "no pg_hba.conf entry" });
    server.phase = .token;
    switch (options.form) {
        .oauth => server.send(server_message.authentication, .{ constants.authentication_sasl, constants.mechanism_oauth ++ "\x00\x00" }),
        .password => server.send(server_message.authentication, .{ constants.authentication_cleartext, "" }),
    }
}

pub fn handle(server: *Server, message: []const u8) void {
    const options = &server.options.token.?;
    if (server.phase == .token_refused) return end_refused(server, options, message);
    const is_right = switch (options.form) {
        .oauth => is_token(message, options.text) catch return server.fault("a login breaks RFC 7628"),
        .password => is_password(message, options.text) catch return server.fault("a password message is malformed"),
    };
    server.tokens_shown += 1;
    if (options.fault == .asks_twice) return ask(server, options);
    if (is_right) return server.greet();
    if (options.form == .password) return run.fail(server, &.{ .severity = .fatal, .code = "28P01", .message = "password authentication failed" });
    server.phase = .token_refused;
    server.send(server_message.authentication, .{ constants.authentication_sasl_continue, options.demand });
}

/// The client says that it has read the demand (RFC 7628 §3.2.3).
fn end_refused(server: *Server, options: *const Options, message: []const u8) void {
    const response = client_message.parse_sasl(message, false) catch return server.fault("a login is malformed");
    if (!std.mem.eql(u8, response.data, constants.oauth_separator)) return server.fault("the end of a refused login is not one separator");
    if (options.fault == .takes_refused) return server.greet();
    run.fail(server, &.{ .severity = .fatal, .code = "28000", .message = "OAuth bearer authentication failed" });
}

fn is_token(message: []const u8, token: []const u8) error{Malformed}!bool {
    const response = client_message.parse_sasl(message, true) catch return error.Malformed;
    if (!std.mem.eql(u8, response.mechanism, constants.mechanism_oauth)) return error.Malformed;
    const start = constants.oauth_first_start;
    const finish = constants.oauth_separator ++ constants.oauth_separator;
    const data = response.data;
    if (data.len < start.len + finish.len or !std.mem.startsWith(u8, data, start) or !std.mem.endsWith(u8, data, finish)) return error.Malformed;
    return std.mem.eql(u8, data[start.len .. data.len - finish.len], token);
}

fn is_password(message: []const u8, password: []const u8) error{Malformed}!bool {
    return std.mem.eql(u8, client_message.parse_password(message) catch return error.Malformed, password);
}
