//! The settings of a server in one text, such as `postgres://app:secret@db.example.com:5432/shop?sslrootcert=ca.pem`.
//! PostgreSQL's documentation has the form, in the section "Connection URIs" of the chapter on libpq. The code that
//! this file agrees with is `conninfo_uri_parse_options` in src/interfaces/libpq/fe-connect.c.
//!
//! libpq uses cleartext when a server has no TLS, unless the text forbids that. trompa checks the certificate unless
//! the text says `sslmode=disable`.
const std = @import("std");
const tls = @import("tls");
const config_module = @import("config.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const Config = config_module.Config;
const Endpoint = config_module.Endpoint;

pub const ConnectionUrl = struct {
    endpoints: [limits.endpoints_max]Endpoint = @splat(.{ .host = .{ .name = "" } }),
    endpoints_count: usize = 0,
    user: []const u8 = "",
    /// Null when the URL has none. The server must then know the user by its certificate, or take it with no question.
    password: ?[]const u8 = null,
    database: ?[]const u8 = null,
    application_name: []const u8 = "",
    /// `sslmode=disable`: everyone on the way can read and change all.
    is_cleartext: bool = false,
    /// `sslrootcert`: the path of a file with the anchors, or `system`. The program reads it, because the library
    /// opens no file.
    root_certificates: ?[]const u8 = null,
    /// `sslcert` and `sslkey`: the paths of the files for `Config.client_certificate`, which the program sets. A URL has both
    /// or none.
    client_certificates: ?[]const u8 = null,
    client_key: ?[]const u8 = null,
    is_binding_required: bool = false,
    tls_start: tls.Start = .request,
    require: @FieldType(Config, "require") = .primary,
    protocol_min: @FieldType(Config, "protocol_min") = .v3_0,
    connect_ns: u64 = constants.connect_ns_default,
    /// `options`, as the command line of the server has them.
    server_options: ?[]const u8 = null,

    pub const Error = error{
        /// The text is no such URL, or it breaks the form of one.
        InvalidUrl,
        /// There are more hosts than `endpoints_max`.
        TooManyHosts,
        /// The URL has a setting that is not in `Setting`. Without this error, a word such as `sslmod` would pass.
        UnknownSetting,
        /// A setting has a value that trompa does not take, such as `sslmode=prefer`. Or one of `sslcert` and `sslkey` is
        /// missing. Or `channel_binding=require` comes with a certificate in place of a password.
        InvalidSetting,
        /// The buffer is shorter than the texts. One with the length of the URL is always long enough.
        NoSpaceLeft,
    };

    /// The settings after the question mark. libpq has more.
    pub const Setting = enum { application_name, channel_binding, connect_timeout, host, min_protocol_version, options, port, sslcert, sslkey, sslmode, sslnegotiation, sslrootcert, target_session_attrs };

    /// Reads the URL. The texts go to `buffer`, which stays where it is until the pool has closed.
    pub fn parse(text: []const u8, buffer: []u8) Error!ConnectionUrl {
        var texts: Texts = .{ .buffer = buffer };
        var url: ConnectionUrl = .{};
        var rest = after_scheme(text) orelse return error.InvalidUrl;
        const user_end = std.mem.indexOfAny(u8, rest, "@/") orelse rest.len;
        if (user_end < rest.len and rest[user_end] == '@') {
            try url.take_user(&texts, rest[0..user_end]);
            rest = rest[user_end + 1 ..];
        }
        const hosts, rest = cut(rest, std.mem.indexOfAny(u8, rest, "/?"));
        try url.take_hosts(&texts, hosts);
        const path, const settings = cut(rest, std.mem.indexOfScalar(u8, rest, '?'));
        if (path.len > 1) url.database = try texts.decode(path[1..]);
        if (settings.len > 1) try url.take_settings(&texts, settings[1..]);
        if ((url.client_certificates == null) != (url.client_key == null)) return error.InvalidSetting;
        // Only a password can bind a login to the certificate of the server. libpq refuses this server too.
        if (url.is_binding_required and url.auth() == .certificate) return error.InvalidSetting;
        return url;
    }

    /// Whether `config` needs anchors. A URL with `sslmode=disable` has no TLS, and neither has a Unix socket.
    pub fn needs_anchors(self: *const ConnectionUrl) bool {
        for (self.endpoints[0..self.endpoints_count]) |*endpoint| {
            if (endpoint.host != .socket_directory) return !self.is_cleartext;
        }
        return false;
    }

    /// The configuration of a pool. It points into this value, which stays where it is until the pool has closed.
    /// `anchors` are the authorities that the program trusts, when `needs_anchors` is true. When `client_certificates` is not
    /// null, the program reads both files and sets `client_certificate`. A pool refuses the configuration until then.
    pub fn config(self: *const ConnectionUrl, anchors: []const tls.Anchor) Config {
        return .{
            .endpoints = self.endpoints[0..self.endpoints_count],
            .user = self.user,
            .database = self.database,
            .application_name = self.application_name,
            .auth = self.auth(),
            .tls = if (self.is_cleartext) .cleartext else .{ .verify = .{ .anchors = anchors } },
            .client_certificate = if (self.client_certificates == null) null else .{ .certificates = "", .key = "" },
            .tls_start = self.tls_start,
            .require = self.require,
            .protocol_min = self.protocol_min,
            .connect_ns = self.connect_ns,
            .server_options = self.server_options,
        };
    }

    fn auth(self: *const ConnectionUrl) config_module.Auth {
        if (self.password) |password| return .{ .scram = .{ .password = password, .is_binding_required = self.is_binding_required } };
        return if (self.client_certificates == null) .trust else .certificate;
    }

    fn take_user(self: *ConnectionUrl, texts: *Texts, text: []const u8) Error!void {
        const user, const password = cut(text, std.mem.indexOfScalar(u8, text, ':'));
        self.user = try texts.decode(user);
        if (password.len > 1) self.password = try texts.decode(password[1..]);
    }

    fn take_hosts(self: *ConnectionUrl, texts: *Texts, text: []const u8) Error!void {
        var hosts = std.mem.splitScalar(u8, text, ',');
        while (hosts.next()) |host| : (self.endpoints_count += 1) {
            if (self.endpoints_count == self.endpoints.len) return error.TooManyHosts;
            self.endpoints[self.endpoints_count] = try read_endpoint(texts, host);
        }
    }

    fn take_settings(self: *ConnectionUrl, texts: *Texts, text: []const u8) Error!void {
        var settings = std.mem.splitScalar(u8, text, '&');
        while (settings.next()) |setting| {
            const name, const value = cut(setting, std.mem.indexOfScalar(u8, setting, '='));
            if (value.len == 0) return error.InvalidUrl;
            try self.set(std.meta.stringToEnum(Setting, name) orelse return error.UnknownSetting, try texts.decode(value[1..]));
        }
    }

    /// The endpoint that a setting changes. libpq also takes a list here, and trompa takes one before the path alone.
    fn only_endpoint(self: *ConnectionUrl, value: []const u8) error{InvalidSetting}!*Endpoint {
        if (self.endpoints_count != 1 or value.len == 0 or std.mem.indexOfScalar(u8, value, ',') != null) return error.InvalidSetting;
        return &self.endpoints[0];
    }

    fn set(self: *ConnectionUrl, setting: Setting, value: []const u8) Error!void {
        switch (setting) {
            .application_name => self.application_name = value,
            .options => self.server_options = value,
            .sslrootcert => self.root_certificates = value,
            .sslcert => self.client_certificates = value,
            .sslkey => self.client_key = value,
            // These two stand for what comes before the question mark, as in `postgres:///shop?host=/var/run/postgresql`.
            .host => (try self.only_endpoint(value)).host = host_of(value),
            .port => (try self.only_endpoint(value)).port = read_number(u16, value) orelse return error.InvalidSetting,
            .connect_timeout => {
                const seconds: u64 = read_number(u32, value) orelse return error.InvalidSetting;
                self.connect_ns = seconds * constants.nanoseconds_per_second;
            },
            // The two other modes that check less than `verify-full` get the whole check. `allow` and `prefer` say that
            // cleartext is good enough, and no connection here falls back to it.
            .sslmode => self.is_cleartext = try choose(bool, value, &.{ .{ "disable", true }, .{ "require", false }, .{ "verify-ca", false }, .{ "verify-full", false } }),
            .sslnegotiation => self.tls_start = try choose(tls.Start, value, &.{ .{ "postgres", .request }, .{ "direct", .direct } }),
            .channel_binding => self.is_binding_required = try choose(bool, value, &.{ .{ "prefer", false }, .{ "require", true } }),
            .min_protocol_version => self.protocol_min = try choose(@FieldType(Config, "protocol_min"), value, &.{ .{ "3.0", .v3_0 }, .{ "3.2", .v3_2 }, .{ "latest", .v3_2 } }),
            .target_session_attrs => self.require = try choose(@FieldType(Config, "require"), value, &.{ .{ "any", .any }, .{ "read-write", .primary }, .{ "primary", .primary } }),
        }
    }
};

/// A text that starts with a slash is the directory of a Unix socket (libpq's documentation, the parameter `host`).
fn host_of(text: []const u8) @FieldType(Endpoint, "host") {
    return if (std.mem.startsWith(u8, text, "/")) .{ .socket_directory = text } else .{ .name = text };
}

fn after_scheme(text: []const u8) ?[]const u8 {
    for ([_][]const u8{ "postgres://", "postgresql://" }) |scheme| {
        if (std.mem.startsWith(u8, text, scheme)) return text[scheme.len..];
    }
    return null;
}

/// What comes before `at`, and what starts there. Without an `at`, the second part is empty.
fn cut(text: []const u8, at: ?usize) struct { []const u8, []const u8 } {
    const end = at orelse text.len;
    return .{ text[0..end], text[end..] };
}

/// A name, an address or the directory of a Unix socket, then the port. Each slash of a directory is `%2F`. Brackets keep
/// the colons of an IPv6 address apart from that of the port.
fn read_endpoint(texts: *Texts, text: []const u8) ConnectionUrl.Error!Endpoint {
    const is_bracketed = text.len > 0 and text[0] == '[';
    const host_end = std.mem.indexOfScalar(u8, text, if (is_bracketed) ']' else ':');
    if (is_bracketed and host_end == null) return error.InvalidUrl;
    const host, const rest = cut(text, host_end);
    const port = rest[@intFromBool(is_bracketed)..];
    if (port.len > 0 and port[0] != ':') return error.InvalidUrl;
    var endpoint: Endpoint = .{ .host = host_of(try texts.decode(host[@intFromBool(is_bracketed)..])) };
    if (port.len > 1) endpoint.port = read_number(u16, port[1..]) orelse return error.InvalidUrl;
    return endpoint;
}

/// Digits alone. `parseInt` also takes a sign and underscores.
fn read_number(comptime Int: type, text: []const u8) ?Int {
    for (text) |character| if (!std.ascii.isDigit(character)) return null;
    return std.fmt.parseInt(Int, text, constants.decimal_base) catch null;
}

fn choose(comptime Choice: type, value: []const u8, choices: []const struct { []const u8, Choice }) error{InvalidSetting}!Choice {
    for (choices) |choice| if (std.mem.eql(u8, value, choice[0])) return choice[1];
    return error.InvalidSetting;
}

/// The texts of the URL, one behind the other.
const Texts = struct {
    buffer: []u8,
    len: usize = 0,

    /// Copies a text. A percent sign and two hexadecimal digits are one byte (RFC 3986 §2.1).
    fn decode(self: *Texts, text: []const u8) ConnectionUrl.Error![]const u8 {
        const start = self.len;
        var index: usize = 0;
        while (index < text.len) : (self.len += 1) {
            if (self.len == self.buffer.len) return error.NoSpaceLeft;
            const is_escape = text[index] == '%';
            self.buffer[self.len] = if (is_escape) try read_escape(text[index..]) else text[index];
            index += if (is_escape) escape_bytes else 1;
        }
        return self.buffer[start..self.len];
    }
};

const escape_bytes = "%00".len;

fn read_escape(text: []const u8) error{InvalidUrl}!u8 {
    if (text.len < escape_bytes) return error.InvalidUrl;
    const byte = std.fmt.parseInt(u8, text[1..escape_bytes], constants.hexadecimal_base) catch return error.InvalidUrl;
    // `parseInt` also takes a sign. A zero byte would end the text for the server.
    if (byte == 0 or !std.ascii.isHex(text[1])) return error.InvalidUrl;
    return byte;
}

// Tests.

const testing = std.testing;
const longest_bytes: usize = 512;

fn expect_error(expected: anyerror, text: []const u8) !void {
    var buffer: [longest_bytes]u8 = undefined;
    try testing.expectError(expected, ConnectionUrl.parse(text, &buffer));
}

test "a URL with each part gives a configuration" {
    var buffer: [longest_bytes]u8 = undefined;
    const url = try ConnectionUrl.parse("postgres://app:s%40cret%2f@db.test:6432/shop?application_name=my%20shop&connect_timeout=3&channel_binding=require" ++
        "&sslmode=verify-full&sslrootcert=/etc/ca.pem&sslnegotiation=direct&target_session_attrs=any&min_protocol_version=3.2&options=-c%20geqo%3Doff", &buffer);
    const config = url.config(&.{});
    try config.check();
    try testing.expectEqual(@as(usize, 1), config.endpoints.len);
    try testing.expectEqualStrings("db.test", config.endpoints[0].host.name);
    try testing.expectEqual(@as(u16, 6432), config.endpoints[0].port);
    try testing.expectEqualStrings("app", config.user);
    try testing.expectEqualStrings("s@cret/", config.auth.scram.password.?);
    try testing.expect(config.auth.scram.is_binding_required);
    try testing.expectEqualStrings("shop", config.database.?);
    try testing.expectEqualStrings("my shop", config.application_name);
    try testing.expectEqualStrings("/etc/ca.pem", url.root_certificates.?);
    try testing.expectEqual(@as(u64, 3_000_000_000), config.connect_ns);
    try testing.expect(config.tls == .verify and config.tls_start == .direct);
    try testing.expect(config.require == .any and config.protocol_min == .v3_2);
    try testing.expectEqualStrings("-c geqo=off", config.server_options.?);
}

test "what a URL leaves out has the default of a configuration" {
    var buffer: [longest_bytes]u8 = undefined;
    const url = try ConnectionUrl.parse("postgresql://app@db.test", &buffer);
    const expected: Config = .{ .endpoints = url.endpoints[0..1], .user = url.user, .auth = .trust, .tls = .{ .verify = .{ .anchors = &.{} } } };
    try testing.expectEqualDeep(expected, url.config(&.{}));
    try testing.expectEqualStrings("app", url.user);
    // The configuration then refuses what nothing can stand for.
    for ([_][]const u8{ "postgres://", "postgres:///shop", "postgres://db.test" }) |text| {
        const partial = try ConnectionUrl.parse(text, &buffer);
        const config = partial.config(&.{});
        try testing.expectError(if (partial.endpoints[0].host.name.len == 0) error.InvalidEndpoints else error.InvalidText, config.check());
    }
}

test "a URL can have several hosts, and an address of IPv6 is in brackets" {
    var buffer: [longest_bytes]u8 = undefined;
    const url = try ConnectionUrl.parse("postgres://app@a.test,b.test:1,[2001:db8::1]:2,[::1],10.0.0.1:/shop", &buffer);
    const expected = [_]struct { []const u8, u16 }{ .{ "a.test", 5432 }, .{ "b.test", 1 }, .{ "2001:db8::1", 2 }, .{ "::1", 5432 }, .{ "10.0.0.1", 5432 } };
    try testing.expectEqual(expected.len, url.config(&.{}).endpoints.len);
    for (expected, url.endpoints[0..expected.len]) |pair, endpoint| {
        try testing.expectEqualStrings(pair[0], endpoint.host.name);
        try testing.expectEqual(pair[1], endpoint.port);
    }
    try testing.expectEqualStrings("shop", url.database.?);
    const most = "postgres://" ++ "a," ** (limits.endpoints_max - 1) ++ "a";
    try testing.expectEqual(limits.endpoints_max, (try ConnectionUrl.parse(most, &buffer)).endpoints_count);
    try expect_error(error.TooManyHosts, most ++ ",a");
}

test "a URL can name the directory of a Unix socket" {
    var buffer: [longest_bytes]u8 = undefined;
    const forms = [_]struct { []const u8, []const u8, u16 }{
        .{ "postgres://app@%2Frun%2fpg/shop", "/run/pg", 5432 },
        .{ "postgres://app@%2Frun%2Fpg:6432/shop", "/run/pg", 6432 },
        .{ "postgres://app@/shop?host=/run/pg&port=6432", "/run/pg", 6432 },
        .{ "postgres://app@db.test:6432/shop?host=%2Frun/pg", "/run/pg", 6432 },
    };
    for (forms) |form| {
        const url = try ConnectionUrl.parse(form[0], &buffer);
        const config = url.config(&.{});
        try config.check();
        try testing.expectEqualStrings(form[1], config.endpoints[0].host.socket_directory);
        try testing.expectEqual(form[2], config.endpoints[0].port);
        try testing.expectEqualStrings("shop", config.database.?);
        try testing.expect(!url.needs_anchors());
    }
    const named = try ConnectionUrl.parse("postgres://app@?port=1&host=db.test", &buffer);
    try testing.expectEqualStrings("db.test", named.endpoints[0].host.name);
    try testing.expectEqual(1, named.endpoints[0].port);
    try testing.expect(named.needs_anchors());
    try testing.expect((try ConnectionUrl.parse("postgres://app@%2Frun,db.test", &buffer)).needs_anchors());
    try testing.expect(!(try ConnectionUrl.parse("postgres://app@%2Frun,db.test?sslmode=disable", &buffer)).needs_anchors());
    for ([_][]const u8{ "a@b,c?host=/run", "a@b,c?port=1", "a@b?host=/run,/tmp", "a@b?host=", "a@b?port=", "a@b?port=1,2", "a@b?port=65536" }) |fault| {
        var text: [longest_bytes]u8 = undefined;
        try expect_error(error.InvalidSetting, try std.fmt.bufPrint(&text, "postgres://{s}", .{fault}));
    }
}

test "a URL names a certificate and its key, or none of them" {
    var buffer: [longest_bytes]u8 = undefined;
    const url = try ConnectionUrl.parse("postgres://app@db.test?sslcert=/etc/app.pem&sslkey=/etc/app.key", &buffer);
    try testing.expectEqualStrings("/etc/app.pem", url.client_certificates.?);
    try testing.expectEqualStrings("/etc/app.key", url.client_key.?);
    try testing.expect(url.config(&.{}).auth == .certificate);
    const with_password = try ConnectionUrl.parse("postgres://app:a@db.test?sslcert=a&sslkey=b", &buffer);
    try testing.expect(with_password.config(&.{}).auth == .scram);
    // A program that does not read the files learns of it, also when it has a password.
    for ([_]*const ConnectionUrl{ &url, &with_password }) |known| {
        try testing.expectError(error.MissingClientCertificate, known.config(&.{}).check());
    }
    for ([_][]const u8{ "sslcert=a", "sslkey=b", "sslcert=a&sslkey=b&channel_binding=require" }) |setting| {
        var text: [longest_bytes]u8 = undefined;
        try expect_error(error.InvalidSetting, try std.fmt.bufPrint(&text, "postgres://app@db.test?{s}", .{setting}));
    }
}

test "only the word disable gives cleartext" {
    var buffer: [longest_bytes]u8 = undefined;
    const modes = .{ .{ "disable", true }, .{ "require", false }, .{ "verify-ca", false }, .{ "verify-full", false } };
    inline for (modes) |mode| {
        const url = try ConnectionUrl.parse("postgres://app@db.test/?sslmode=" ++ mode[0], &buffer);
        try testing.expectEqual(mode[1], url.config(&.{}).tls == .cleartext);
        try testing.expectEqual(@as(?[]const u8, null), url.database);
    }
    for ([_][]const u8{ "allow", "prefer", "", "Disable" }) |mode| {
        const start = "postgres://app@db.test?sslmode=";
        var text: [longest_bytes]u8 = undefined;
        try expect_error(error.InvalidSetting, try std.fmt.bufPrint(&text, "{s}{s}", .{ start, mode }));
    }
}

test "a text that is no such URL is refused" {
    const faults = [_][]const u8{
        "",                                "db.test",              "http://app@db.test",   "postgres:/db.test",
        "postgres://app@db.test:x",        "postgres://a@b:65536", "postgres://a@b:1:2",   "postgres://a@[::1",
        "postgres://a@[::1]5432",          "postgres://a%@b",      "postgres://a%4@b",     "postgres://a%4g@b",
        "postgres://a%+4@b",               "postgres://a%00@b",    "postgres://a@b/c%zz",  "postgres://a@b?sslmode",
        "postgres://a@b?sslmode=require&", "postgres://a:pa/ss@b", "postgres://a@b:5_432", "postgres://a@b:+5432",
    };
    for (faults) |text| try expect_error(error.InvalidUrl, text);
    for ([_][]const u8{ "sslmod=require", "search_path=shop", "=", "SSLMODE=require" }) |setting| {
        var text: [longest_bytes]u8 = undefined;
        try expect_error(error.UnknownSetting, try std.fmt.bufPrint(&text, "postgres://a@b?{s}", .{setting}));
    }
    for ([_][]const u8{ "connect_timeout=x", "connect_timeout=-1", "channel_binding=disable", "sslnegotiation=", "target_session_attrs=standby", "min_protocol_version=2.0" }) |setting| {
        var text: [longest_bytes]u8 = undefined;
        try expect_error(error.InvalidSetting, try std.fmt.bufPrint(&text, "postgres://a@b?{s}", .{setting}));
    }
}

test "a buffer with the length of the texts is long enough, and a shorter one fails" {
    const text = "postgres://app:secret@db.test/shop?application_name=x";
    const texts = "appsecretdb.testshopx";
    var buffer: [texts.len]u8 = undefined;
    _ = try ConnectionUrl.parse(text, &buffer);
    try testing.expectEqualStrings(texts, &buffer);
    for (0..texts.len) |size| try testing.expectError(error.NoSpaceLeft, ConnectionUrl.parse(text, buffer[0..size]));
}
