//! A login that shows a token or a password as it is: the server takes it or refuses it, and no other answer starts a
//! session.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const link_module = @import("connection_link.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const sim = @import("sim");
const wire = @import("wire");
const Fixture = @import("tls_fixtures.zig").Fixture;
const Link = link_module.Link;
const Options = link_module.Options;

const scenario = &fixtures.scenarios[0];
const right: []const u8 = "eyJhbGciOiJ.eyJpc3MiOiJ-_~+/==";
const wrong: []const u8 = "expired";

const Form = @FieldType(Options.Token, "form");

fn options_of(fixture: *const Fixture, form: Form, text: []const u8, fault: sim.server_token.Options.Fault) Options {
    return .{
        .tls = fixture.options(),
        .token = .{ .form = form, .text = text },
        .server = .{ .token = .{ .form = if (form == .oauth) .oauth else .password, .text = right, .fault = fault } },
    };
}

fn expect_start(link: *Link, options: *const Options) !void {
    try link.run(scenario, options);
    try testing.expectEqual(null, link.closed);
    try testing.expectEqual(scenario.requests.len, link.ended);
    try testing.expectEqual(null, link.demand.view());
    try link.check_claims();
}

fn expect_closed(link: *Link, options: *const Options, cause: connection.CloseCause, state: ?core.SqlState) !void {
    try link.run(scenario, options);
    try testing.expectEqual(cause, link.closed);
    try testing.expectEqual(state, link.closed_by);
    try testing.expect(!link.has_started and link.submitted == 0);
    try testing.expectEqual(null, link.server.violation);
}

test "a server takes a token and a password that go to it as they are" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    for ([_]Form{ .oauth, .password }) |form| {
        try expect_start(&link, &options_of(&fixture, form, right, .none));
        try testing.expectEqual(1, link.server.tokens_shown);
        try testing.expect(!link.connection.has_shown_credential());
    }
}

test "a server refuses a token and says which one it wants, and it refuses a password" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    var link: Link = undefined;
    try expect_closed(&link, &options_of(&fixture, .oauth, wrong, .none), .server, .invalid_authorization_specification);
    try testing.expectEqualStrings(sim.constants.token_demand, link.demand.view().?);
    try testing.expect(link.connection.has_shown_credential());
    try expect_closed(&link, &options_of(&fixture, .password, wrong, .none), .server, .invalid_password);
    try testing.expectEqual(null, link.demand.view());
    try testing.expect(link.connection.has_shown_credential());
}

test "a demand that is too long is cut at a whole character" {
    const longest = connection.limits.token_demand_bytes_max;
    var demand: connection.TokenDemand = .{};
    try testing.expectEqual(null, demand.view());
    demand.store("{" ++ "é" ** (longest / 2));
    try testing.expectEqualStrings("{" ++ "é" ** (longest / 2 - 1), demand.view().?);
}

test "a token goes to no server that asks for something else or asks for nothing" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    const with_scram: sim.server.Options = .{ .login = .{ .password = right } };
    var link: Link = undefined;
    for ([_]Form{ .oauth, .password }) |form| {
        try expect_closed(&link, &options_of(&fixture, form, right, .asks_nothing), .authentication, null);
        try testing.expect(!link.connection.has_shown_credential());
        try expect_closed(&link, &options_of(&fixture, form, right, .asks_twice), .protocol, null);
        try testing.expectEqual(1, link.server.tokens_shown);
        var other = options_of(&fixture, form, right, .none);
        other.server.token.?.form = if (form == .oauth) .password else .oauth;
        try expect_closed(&link, &other, .authentication, null);
        try testing.expectEqual(0, link.server.tokens_shown);
        other.server = with_scram;
        try expect_closed(&link, &other, .authentication, null);
    }
    // The server refused the token, so its "AuthenticationOk" is no login.
    try expect_closed(&link, &options_of(&fixture, .oauth, wrong, .takes_refused), .protocol, null);
}

test "a login with a token that is cut or ended at each byte starts a whole session or none" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    for ([_]Form{ .oauth, .password }) |form| {
        for ([_][]const u8{ right, wrong }) |text| {
            const options = options_of(&fixture, form, text, .none);
            var link: Link = undefined;
            try link.run(scenario, &options);
            try cut_each_byte(&link, &options, .{ .to_server = link.options.to_server.delivered, .to_client = link.options.to_client.delivered }, link.closed);
        }
    }
}

/// The bytes of a whole run.
const Delivered = struct { to_server: usize, to_client: usize };

fn cut_each_byte(link: *Link, options: *const Options, delivered: Delivered, closed: ?connection.CloseCause) !void {
    for (0..delivered.to_server + 1) |at| {
        var changed = options.*;
        changed.to_server.cut_at = at;
        try link.run(scenario, &changed);
        try testing.expectEqual(closed, link.closed);
        changed.to_server = .{ .end_at = at };
        try link.run(scenario, &changed);
        try link.check_claims();
    }
    for (0..delivered.to_client + 1) |at| {
        var changed = options.*;
        changed.to_client.cut_at = at;
        try link.run(scenario, &changed);
        try testing.expectEqual(closed, link.closed);
        changed.to_client = .{ .end_at = at };
        try link.run(scenario, &changed);
        try link.check_claims();
    }
}
