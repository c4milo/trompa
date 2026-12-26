//! What a program says of its server, and how long the pool waits for each thing (docs/design.md §9 and §10).
const std = @import("std");
const connection = @import("connection");
const scram = @import("scram");
const tls = @import("tls");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const Address = @import("core").Address;
/// A setting of PostgreSQL, such as `.{ .name = "search_path", .value = "shop, public" }`.
pub const SessionSetting = connection.SessionSetting;
const settings_max = connection.limits.session_settings_max;

pub const Endpoint = struct {
    host: union(enum) {
        name: []const u8,
        address: Address,
        /// The directory of the Unix socket of a server on the same machine, such as `/var/run/postgresql`. PostgreSQL has
        /// no TLS on such a socket. So the pool uses none there, and `Config.tls` says nothing of this endpoint.
        /// `Auth.trust` fits a server that knows the user by `peer`. The permissions of the directory alone say which program
        /// can listen there.
        socket_directory: []const u8,
    },
    /// It is also a part of the name of a Unix socket.
    port: u16 = constants.port,
    /// The DNS name that the certificate must carry, when it is not `host`.
    server_name: ?[]const u8 = null,

    pub fn certificate_name(self: *const Endpoint) ?[]const u8 {
        return self.server_name orelse switch (self.host) {
            .name => |name| name,
            .address, .socket_directory => null,
        };
    }
};

/// Where a server listens on its own machine.
pub const UnixSocket = struct {
    directory: []const u8,
    port: u16,

    /// The longest path that a pool takes. A program that runs the operations itself makes its buffer from it.
    pub const path_bytes_max = limits.socket_path_bytes_max;

    /// Writes the path of the socket's file: `UNIXSOCK_PATH` of PostgreSQL's pqcomm.h.
    pub fn write_path(self: *const UnixSocket, buffer: []u8) error{NoSpaceLeft}![]const u8 {
        return std.fmt.bufPrint(buffer, "{s}/.s.PGSQL.{d}", .{ self.directory, self.port });
    }
};

/// How the program and the server prove who they are.
pub const Auth = union(enum) {
    /// The server takes the user with no question, and proves nothing. The program writes this word itself.
    trust,
    /// The server knows the user by `Config.client_certificate`: the method `cert` of its pg_hba.conf. The server proves
    /// itself with its own certificate, so this needs TLS.
    certificate,
    scram: struct {
        /// Null: the pool asks the program with a `credential_wanted` event, and `set_password` is the answer.
        password: ?[]const u8,
        /// Whether to refuse a server that does not bind the login to its certificate.
        is_binding_required: bool = false,
        iterations_min: u32 = scram.constants.iterations_min_default,
        iterations_max: u32 = scram.constants.iterations_max_default,
    },
    /// The program shows what another service gave it. The pool asks for it with a `credential_wanted` event, and
    /// `set_token` is the answer. The server proves itself with its certificate alone, so this needs TLS.
    token: struct { form: TokenForm },
};

/// How a token goes to the server. In both forms, a server that gets it can use it as the program does.
pub const TokenForm = enum {
    /// As a token of OAuth 2.0, with the SASL mechanism OAUTHBEARER (RFC 7628). PostgreSQL has it since version 18.
    oauth,
    /// In the place of a password. The servers of cloud providers take their tokens so, and it is how a server asks that
    /// checks a password with PAM or LDAP.
    password_in_clear_text,
};

/// How the program knows that the server is the right one.
pub const Tls = union(enum) {
    /// The certificate reaches one of the anchors, is valid now, and carries the name of the endpoint. When
    /// there are pins, a certificate of the chain must also have one of these keys.
    verify: struct { anchors: []const tls.Anchor, pins: []const tls.Pin = &.{} },
    /// The server has one of these keys, and its certificate can say anything else.
    pins: struct { pins: []const tls.Pin },
    /// Everyone on the way can read and change all. The program writes this word itself.
    cleartext,
};

/// Each slice stays where it is until the pool has closed, but for the password, which the pool copies.
pub const Config = struct {
    /// The pool stays with the one that works, and tries the next one when it fails. A connection to a replica takes each
    /// endpoint that is one. So each replica needs an endpoint of its own.
    endpoints: []const Endpoint,
    user: []const u8,
    /// Null for the database that has the name of the user.
    database: ?[]const u8 = null,
    application_name: []const u8 = "",
    auth: Auth,
    tls: Tls,
    /// What the program shows when the server asks for a certificate, on each connection with TLS. It is for `auth =
    /// .certificate`, and for a server that wants a certificate beside a password. The pool copies both texts in `init`, so
    /// they can go after that. `set_client_certificate` changes it.
    client_certificate: ?tls.ClientCertificate = null,
    tls_start: tls.Start = .request,
    /// Which servers the pool takes. A primary is one that takes writes.
    require: enum { primary, any } = .primary,
    /// Who answers a request for a replica while no replica works. `wait` keeps it until one works or until its deadline.
    without_replica: enum { use_primary, wait } = .use_primary,
    protocol_min: enum(u32) { v3_0 = 0x0003_0000, v3_2 = 0x0003_0002 } = .v3_0,
    /// The server ends a statement that takes longer, also when this program has died. With zero, the setting of the server
    /// holds. A connection pooler such as PgBouncer refuses this setting unless it is told to ignore it.
    statement_timeout_ms: u32 = constants.statement_timeout_ms_default,
    /// Settings of PostgreSQL for each session, such as `search_path`. They cost no round trip.
    settings: []const SessionSetting = &.{},
    /// Options as the command line of the server has them, such as `-c geqo=off`. It is libpq's parameter `options`.
    server_options: ?[]const u8 = null,
    /// SQL that runs at the start of each session, before its first request. A session on which it fails takes no request.
    /// The connections of `listen` and `replicate` do not run it.
    session_sql: []const u8 = "",
    /// For each address.
    connect_ns: u64 = constants.connect_ns_default,
    /// From the TCP connection to the first request.
    startup_ns: u64 = constants.startup_ns_default,
    /// How long a request that was canceled can wait for the server's answer. Then its connection closes.
    cancel_wait_ns: u64 = constants.cancel_wait_ns_default,
    idle_probe_ns: u64 = constants.idle_probe_ns_default,
    probe_wait_ns: u64 = constants.probe_wait_ns_default,
    connection_age_ns: u64 = constants.connection_age_ns_default,
    /// How long the server of a replication can say nothing. Then its connection closes, and the pool opens another one. When
    /// a server needs longer for one transaction, the replication does not get past that transaction.
    /// PostgreSQL has the same option for a standby: `wal_receiver_timeout`.
    replication_timeout_ns: u64 = constants.replication_timeout_ns_default,
    backoff_ns_min: u64 = constants.backoff_ns_min_default,
    backoff_ns_max: u64 = constants.backoff_ns_max_default,

    pub fn check(self: *const Config) InitError!void {
        if (self.endpoints.len == 0 or self.endpoints.len > limits.endpoints_max) return error.InvalidEndpoints;
        for (self.endpoints) |*endpoint| try self.check_endpoint(endpoint);
        try self.check_texts();
        try self.check_settings();
        try self.check_waits();
        try self.check_certificate();
        try self.check_auth();
    }

    fn check_certificate(self: *const Config) InitError!void {
        const certificate = self.client_certificate orelse return if (self.auth == .certificate) error.MissingClientCertificate;
        if (self.tls == .cleartext) return error.CertificateNeedsTls;
        if (self.auth == .certificate and self.has_socket_directory()) return error.CertificateNeedsTls;
        // A URL named the files, and the program did not read them.
        if (certificate.certificates.len == 0) return error.MissingClientCertificate;
    }

    fn check_auth(self: *const Config) InitError!void {
        switch (self.auth) {
            .trust, .certificate => {},
            .scram => |*login| {
                if (login.password) |password| try scram.check_password(password);
                if (login.iterations_min == 0 or login.iterations_min > login.iterations_max) return error.InvalidLimit;
            },
            .token => if (self.tls == .cleartext or self.has_socket_directory()) return error.TokenNeedsTls,
        }
    }

    fn has_socket_directory(self: *const Config) bool {
        for (self.endpoints) |*endpoint| if (endpoint.host == .socket_directory) return true;
        return false;
    }

    /// The same, for a pool that has `count` connections to replicas.
    pub fn check_replicas(self: *const Config, count: usize) InitError!void {
        if (count > 0 and self.require == .any) return error.ReplicaNeedsPrimary;
        if (count == 0 and self.without_replica == .wait) return error.MissingReplicaConnections;
    }

    fn check_texts(self: *const Config) InitError!void {
        if (self.user.len == 0) return error.InvalidText;
        for ([_][]const u8{ self.user, self.database orelse "", self.application_name, self.server_options orelse "", self.session_sql }) |text| {
            if (has_zero(text)) return error.InvalidText;
        }
    }

    fn check_settings(self: *const Config) InitError!void {
        if (self.settings.len > settings_max) return error.InvalidSetting;
        for (self.settings) |*setting| {
            if (setting.name.len == 0 or has_zero(setting.name) or has_zero(setting.value)) return error.InvalidSetting;
            // "StartupMessage" keeps the names with this prefix for the protocol.
            if (std.mem.startsWith(u8, setting.name, "_pq_.")) return error.InvalidSetting;
            for (names_taken) |name| if (std.ascii.eqlIgnoreCase(setting.name, name)) return error.InvalidSetting;
        }
    }

    /// Each has a field of its own here, or trompa needs a value of its own.
    const names_taken = [_][]const u8{ "user", "database", "options", "replication", "client_encoding", "application_name", "statement_timeout" };

    fn check_waits(self: *const Config) InitError!void {
        if (self.backoff_ns_min == 0 or self.backoff_ns_min > self.backoff_ns_max) return error.InvalidLimit;
        for ([_]u64{ self.connect_ns, self.startup_ns, self.cancel_wait_ns, self.idle_probe_ns, self.probe_wait_ns, self.connection_age_ns, self.replication_timeout_ns }) |wait_ns| {
            if (wait_ns == 0) return error.InvalidLimit;
        }
    }

    fn check_endpoint(self: *const Config, endpoint: *const Endpoint) InitError!void {
        switch (endpoint.host) {
            .name => |name| if (name.len == 0 or name.len > limits.host_bytes_max) return error.InvalidEndpoints,
            .address => {},
            .socket_directory => |directory| return check_socket(&.{ .directory = directory, .port = endpoint.port }),
        }
        if (self.tls == .verify and endpoint.certificate_name() == null) return error.MissingServerName;
    }

    fn check_socket(socket: *const UnixSocket) InitError!void {
        if (socket.directory.len == 0 or std.mem.indexOfScalar(u8, socket.directory, 0) != null) return error.InvalidEndpoints;
        var path: [limits.socket_path_bytes_max]u8 = undefined;
        _ = socket.write_path(&path) catch return error.InvalidEndpoints;
    }

    /// What a TLS session with `endpoint` trusts. Null in cleartext.
    pub fn trust(self: *const Config, endpoint: *const Endpoint) ?tls.Trust {
        if (endpoint.host == .socket_directory) return null;
        return switch (self.tls) {
            .cleartext => null,
            .verify => |*verify| .{ .verify = .{ .anchors = verify.anchors, .pins = verify.pins, .server_name = endpoint.certificate_name().? } },
            .pins => |*pinned| .{ .pins = .{ .pins = pinned.pins, .server_name = endpoint.certificate_name() } },
        };
    }
};

fn has_zero(text: []const u8) bool {
    return std.mem.indexOfScalar(u8, text, 0) != null;
}

pub const InitError = error{
    /// No endpoint, more than `endpoints_max`, or a name or a directory that is empty or too long.
    InvalidEndpoints,
    /// An endpoint is an address, and nothing says which name its certificate must carry.
    MissingServerName,
    /// The user is empty, or a text holds a zero byte.
    InvalidText,
    /// A wait is zero, or a least value is more than its most.
    InvalidLimit,
    /// There is no anchor and no pin, or too many, or the name of a server is no DNS name.
    InvalidTls,
    /// The texts of the startup message, `Config.session_sql`, or the messages with a client certificate do not fit in
    /// `output_bytes`.
    TextsTooLong,
    /// A setting has no name, a zero byte, or a name that `Config` has a field for. Or there are more than
    /// `session_settings_max`.
    InvalidSetting,
    PasswordNotAscii,
    PasswordTooLong,
    /// `Config.auth` is `token`, and `Config.tls` is `cleartext` or an endpoint is a Unix socket.
    TokenNeedsTls,
    /// `Config.auth` is `certificate`, and `Config.client_certificate` is null. Or a `ConnectionUrl` named the files, and the
    /// program did not read them.
    MissingClientCertificate,
    /// A text of `Config.client_certificate` is not what `ClientCertificate` asks for, or the key is of another certificate.
    InvalidClientCertificate,
    /// `Config` has a client certificate, and `Config.tls` is `cleartext`. Or `Config.auth` is `certificate`, and an endpoint
    /// is a Unix socket.
    CertificateNeedsTls,
    /// The pool has connections to replicas, and `Config.require` is `any`, so that it does not know a primary.
    ReplicaNeedsPrimary,
    /// `Config.without_replica` is `wait`, and the pool has no connection to a replica.
    MissingReplicaConnections,
};

// Tests.

const testing = std.testing;
const address: Address = .{ .family = .ipv4, .bytes = @splat(0) };

const lock_timeout: SessionSetting = .{ .name = "lock_timeout", .value = "2s" };

fn cleartext(endpoints: []const Endpoint) Config {
    return .{ .endpoints = endpoints, .user = "app", .auth = .trust, .tls = .cleartext };
}

test "a configuration that cannot work is refused" {
    const named = [_]Endpoint{.{ .host = .{ .name = "db.test" } }};
    const good = cleartext(&named);
    try good.check();
    var with_most = good;
    with_most.settings = &(.{lock_timeout} ** settings_max);
    try with_most.check();
    try testing.expectError(error.InvalidEndpoints, cleartext(&.{}).check());
    try testing.expectError(error.InvalidEndpoints, cleartext(&(named ** (limits.endpoints_max + 1))).check());
    try testing.expectError(error.InvalidEndpoints, cleartext(&.{.{ .host = .{ .name = "" } }}).check());
    try testing.expectError(error.InvalidEndpoints, cleartext(&.{.{ .host = .{ .name = "a" ** (limits.host_bytes_max + 1) } }}).check());
    inline for (.{
        .{ "user", "", error.InvalidText },
        .{ "user", "a\x00b", error.InvalidText },
        .{ "database", "a\x00b", error.InvalidText },
        .{ "application_name", "\x00", error.InvalidText },
        .{ "server_options", "\x00", error.InvalidText },
        .{ "session_sql", "SELECT 1\x00", error.InvalidText },
        .{ "settings", &.{SessionSetting{ .name = "", .value = "1" }}, error.InvalidSetting },
        .{ "settings", &.{SessionSetting{ .name = "a\x00b", .value = "1" }}, error.InvalidSetting },
        .{ "settings", &.{SessionSetting{ .name = "a", .value = "1\x00" }}, error.InvalidSetting },
        .{ "settings", &.{SessionSetting{ .name = "_pq_.a", .value = "1" }}, error.InvalidSetting },
        .{ "settings", &.{SessionSetting{ .name = "Statement_Timeout", .value = "1" }}, error.InvalidSetting },
        .{ "settings", &(.{lock_timeout} ** (settings_max + 1)), error.InvalidSetting },
        .{ "auth", Auth{ .scram = .{ .password = "é" } }, error.PasswordNotAscii },
        .{ "auth", Auth{ .scram = .{ .password = null, .iterations_min = 0 } }, error.InvalidLimit },
        .{ "auth", Auth{ .token = .{ .form = .oauth } }, error.TokenNeedsTls },
        .{ "auth", Auth{ .scram = .{ .password = "a", .iterations_min = 2, .iterations_max = 1 } }, error.InvalidLimit },
        .{ "backoff_ns_min", 0, error.InvalidLimit },
        .{ "backoff_ns_max", 1, error.InvalidLimit },
        .{ "connect_ns", 0, error.InvalidLimit },
        .{ "cancel_wait_ns", 0, error.InvalidLimit },
    }) |case| {
        var config = good;
        @field(config, case[0]) = case[1];
        try testing.expectError(case[2], config.check());
    }
}

test "a login with a certificate needs one, and TLS" {
    const shown: tls.ClientCertificate = .{ .certificates = "-", .key = "-" };
    var config = cleartext(&.{.{ .host = .{ .name = "db.test" } }});
    config.auth = .certificate;
    try testing.expectError(error.MissingClientCertificate, config.check());
    for ([_]Auth{ .certificate, .trust }) |auth| {
        config.auth = auth;
        config.client_certificate = shown;
        config.tls = .cleartext;
        try testing.expectError(error.CertificateNeedsTls, config.check());
        config.tls = .{ .verify = .{ .anchors = &.{} } };
        try config.check();
    }
    config.endpoints = &.{ .{ .host = .{ .name = "db.test" } }, .{ .host = .{ .socket_directory = "/run/pg" } } };
    // The server on the socket asks for no certificate, and it can still ask for a password.
    try config.check();
    config.auth = .certificate;
    try testing.expectError(error.CertificateNeedsTls, config.check());
}

test "a pool with replicas knows its primary, and one without them waits for none" {
    var config = cleartext(&.{});
    try config.check_replicas(0);
    try config.check_replicas(1);
    config.require = .any;
    try config.check_replicas(0);
    try testing.expectError(error.ReplicaNeedsPrimary, config.check_replicas(1));
    config.require = .primary;
    config.without_replica = .wait;
    try config.check_replicas(1);
    try testing.expectError(error.MissingReplicaConnections, config.check_replicas(0));
}

test "a Unix socket has its path from its directory and its port, and no TLS" {
    const longest = "/" ++ "d" ** (limits.socket_path_bytes_max - "//.s.PGSQL.5432".len);
    var path: [limits.socket_path_bytes_max]u8 = undefined;
    const socket: UnixSocket = .{ .directory = "/run/pg", .port = 6432 };
    try testing.expectEqualStrings("/run/pg/.s.PGSQL.6432", try socket.write_path(&path));
    var config = cleartext(&.{.{ .host = .{ .socket_directory = longest } }});
    try config.check();
    config.auth = .{ .token = .{ .form = .oauth } };
    config.tls = .{ .verify = .{ .anchors = &.{} } };
    try testing.expectError(error.TokenNeedsTls, config.check());
    config.auth = .trust;
    // No certificate has to name this endpoint.
    try config.check();
    try testing.expectEqual(null, config.trust(&config.endpoints[0]));
    for ([_][]const u8{ "", longest ++ "d", "/run\x00/pg" }) |directory| {
        config.endpoints = &.{.{ .host = .{ .socket_directory = directory } }};
        try testing.expectError(error.InvalidEndpoints, config.check());
    }
}

test "an endpoint that is an address must say the name of its certificate" {
    var config = cleartext(&.{.{ .host = .{ .address = address } }});
    try config.check();
    config.tls = .{ .verify = .{ .anchors = &.{} } };
    try testing.expectError(error.MissingServerName, config.check());
    config.endpoints = &.{.{ .host = .{ .address = address }, .server_name = "db.test" }};
    try config.check();
    try testing.expectEqualStrings("db.test", config.trust(&config.endpoints[0]).?.verify.server_name);
    config.tls = .{ .pins = .{ .pins = &.{} } };
    try testing.expectEqualStrings("db.test", config.trust(&config.endpoints[0]).?.pins.server_name.?);
}
