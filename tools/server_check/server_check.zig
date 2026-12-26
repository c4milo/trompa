//! Checks trompa against a real server, over TLS and with SCRAM. tools/check_servers.py starts the servers and runs
//! this program, once for each part:
//!
//!     server_check start <request|direct|cleartext> <3.0|3.2> <ready, or the cause of the failure>
//!     server_check tables
//!     server_check types
//!     server_check named_types
//!     server_check extensions <hstore|vector>
//!     server_check requests
//!     server_check nested
//!     server_check copies
//!     server_check channels
//!     server_check logs
//!     server_check schema
//!     server_check polled
//!     server_check login <asked_password|clear_text|bearer>
//!     server_check certificates <server|pooler>
//!     server_check socket <user, for a name in the output>
//!     server_check idle
//!     server_check settings
//!     server_check refused_settings <unknown_setting|bad_value|failing_sql|open_transaction>
//!     server_check pooler
//!     server_check losses
//!     server_check replication
//!     server_check first_copy
//!     server_check failover <port of the standby>
//!     server_check replicas <port of the first replica> <port of the second one>
//!
//! The variables that the examples read say where the server is. `losses`, `replication`, `failover`
//! and `replicas` write orders to the output, such as when a server must die.
const std = @import("std");
const common = @import("common");
const rotor = @import("rotor");
const trompa = @import("trompa");
const certificate_checks = @import("certificate_checks.zig");
const copy_checks = @import("copy_checks.zig");
const credential_checks = @import("credential_checks.zig");
const listen_checks = @import("listen_checks.zig");
const log_checks = @import("log_checks.zig");
const loss_checks = @import("loss_checks.zig");
const named_type_checks = @import("named_type_checks.zig");
const nested_checks = @import("nested_checks.zig");
const polled_checks = @import("polled_checks.zig");
const pooler_checks = @import("pooler_checks.zig");
const first_copy_checks = @import("first_copy_checks.zig");
const replica_checks = @import("replica_checks.zig");
const replication_checks = @import("replication_checks.zig");
const request_checks = @import("request_checks.zig");
const schema_checks = @import("schema_checks.zig");
const session_checks = @import("session_checks.zig");
const statements = @import("statements.zig");
const type_checks = @import("type_checks.zig");
const client_module = @import("client.zig");
const Client = client_module.Client;

const Part = enum { start, tables, types, named_types, extensions, requests, nested, copies, channels, logs, schema, polled, login, certificates, socket, idle, settings, refused_settings, pooler, losses, replication, first_copy, failover, replicas };
const CertificateReader = enum { server, pooler };
const TlsMode = enum { request, direct, cleartext };

/// Shorter than the default, so that a pool finds a server that starts again.
const backoff_ns_max: u64 = 500 * std.time.ns_per_ms;

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;
var replica_client: replica_checks.Client = undefined;
var first_copy_client: first_copy_checks.Client = undefined;
var replication_client: @import("follower.zig").Client = undefined;
var endpoints: [1 + replica_checks.replicas_count]trompa.Endpoint = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    const config = &settings.config;
    const io = init.io;
    // Without TLS there is no certificate that a password can be bound to. A pooler can lack SCRAM-SHA-256-PLUS.
    const binding = init.environ_map.get("PGCHANNELBINDING") orelse "require";
    if (config.tls != .cleartext) config.auth.scram.is_binding_required = std.mem.eql(u8, binding, "require");
    config.backoff_ns_max = backoff_ns_max;
    config.statement_timeout_ms = 0;

    var arguments = init.minimal.args.iterate();
    _ = arguments.next();
    switch (try next_of(Part, &arguments)) {
        .start => try check_start(io, config, &arguments),
        .tables => {
            try client.open(io, &loop, config);
            const script = try client.inner.submit_script(statements.tables, client_module.options);
            _ = try client.expect_done(script, .committed);
            try client.close();
        },
        .types => {
            try client.open(io, &loop, config);
            try type_checks.run(&client);
            try client.close();
        },
        .named_types => try check_requests(io, config, &named_type_checks.checks),
        .extensions => {
            const extension = try next_of(named_type_checks.Extension, &arguments);
            try client.open(io, &loop, config);
            try named_type_checks.check_extension(&client, extension);
            try client.close();
        },
        .requests => try check_requests(io, config, &request_checks.checks),
        .nested => try check_requests(io, config, &nested_checks.checks),
        .copies => try check_requests(io, config, &copy_checks.checks),
        .channels => try check_requests(io, config, &listen_checks.checks),
        .logs => try check_requests(io, config, &log_checks.checks),
        .schema => try check_requests(io, config, &schema_checks.checks),
        .polled => try check_requests(io, config, &polled_checks.checks),
        .login => {
            const kind = try next_of(credential_checks.Kind, &arguments);
            credential_checks.configure(config, kind);
            try client.open(io, &loop, config);
            try credential_checks.run(&client, kind);
            try client.close();
        },
        .certificates => {
            const root = init.environ_map.get("PGSSLROOTCERT") orelse return error.NoRootCertificate;
            const directory = std.fs.path.dirname(root) orelse ".";
            var checks: certificate_checks.Checks = .{ .io = io, .loop = &loop, .client = &client, .config = config.*, .directory = directory };
            switch (try next_of(CertificateReader, &arguments)) {
                .server => try checks.run(),
                .pooler => try checks.run_pooled(),
            }
        },
        .socket => {
            try client.open(io, &loop, config);
            try request_checks.over_socket(&client);
            try client.close();
        },
        .idle => {
            config.idle_probe_ns = request_checks.idle_probe_ns;
            config.probe_wait_ns = request_checks.probe_wait_ns;
            try client.open(io, &loop, config);
            try request_checks.idle(&client);
            try client.close();
        },
        .settings => {
            session_checks.configure(config);
            try client.open(io, &loop, config);
            try session_checks.run(&client);
            try client.close();
        },
        .refused_settings => {
            const refused = try next_of(session_checks.Refused, &arguments);
            session_checks.configure_refused(config, refused);
            try client.open(io, &loop, config);
            try session_checks.run_refused(&client, refused);
            try client.close();
        },
        .pooler => {
            config.statement_timeout_ms = request_checks.statement_timeout_ms;
            try client.open(io, &loop, config);
            try pooler_checks.run_refused(&client);
            try client.close();
            config.statement_timeout_ms = 0;
            try client.open(io, &loop, config);
            try pooler_checks.run(&client);
            try client.close();
        },
        .losses => {
            try client.open(io, &loop, config);
            try loss_checks.lose_server(&client);
            try client.close();
        },
        .replication => {
            try replication_client.open(io, &loop, config);
            try replication_checks.run(&replication_client);
            try replication_client.close();
        },
        .first_copy => {
            try first_copy_client.open(io, &loop, config);
            try first_copy_checks.run(&first_copy_client);
            try first_copy_client.close();
        },
        .failover => try check_failover(io, config, try next_port(&arguments)),
        .replicas => try check_replicas(io, config, .{ try next_port(&arguments), try next_port(&arguments) }),
    }
}

fn next_of(comptime Enum: type, arguments: *std.process.Args.Iterator) !Enum {
    return std.meta.stringToEnum(Enum, arguments.next() orelse return error.MissingArgument) orelse error.UnknownArgument;
}

fn next_port(arguments: *std.process.Args.Iterator) !u16 {
    return std.fmt.parseInt(u16, arguments.next() orelse return error.NoPort, 10);
}

/// Opens one session, and looks whether it is ready or why it is not.
fn check_start(io: std.Io, config: *trompa.Config, arguments: *std.process.Args.Iterator) !void {
    switch (try next_of(TlsMode, arguments)) {
        .request => {},
        .direct => config.tls_start = .direct,
        .cleartext => {
            config.tls = .cleartext;
            config.auth.scram.is_binding_required = false;
        },
    }
    const version = arguments.next() orelse return error.MissingArgument;
    config.protocol_min = if (std.mem.eql(u8, version, "3.2")) .v3_2 else .v3_0;
    const expected = arguments.next() orelse return error.MissingArgument;
    try client.open(io, &loop, config);
    if (std.mem.eql(u8, expected, "ready")) {
        try client.execute("SELECT 1");
    } else {
        const failure = try client.connect_failure();
        if (!std.mem.eql(u8, expected, @tagName(failure.cause))) {
            std.debug.print("expected {s}, found {t}\n", .{ expected, failure.cause });
            return error.UnexpectedCause;
        }
    }
    try client.close();
}

fn check_requests(io: std.Io, config: *trompa.Config, checks: []const request_checks.Check) !void {
    config.statement_timeout_ms = request_checks.statement_timeout_ms;
    try client.open(io, &loop, config);
    for (checks) |check| {
        check.run(&client) catch |err| {
            std.debug.print("{s}: {t}\n", .{ check.name, err });
            return err;
        };
    }
    try client.close();
}

/// The standby comes first, so the pool must pass over it.
fn check_failover(io: std.Io, config: *trompa.Config, standby_port: u16) !void {
    const primary_port = config.endpoints[0].port;
    endpoints = @splat(config.endpoints[0]);
    endpoints[0].port = standby_port;
    config.endpoints = endpoints[0..1];
    config.require = .any;
    try client.open(io, &loop, config);
    try loss_checks.read_standby(&client, standby_port);
    try client.close();

    config.endpoints = endpoints[0..2];
    config.require = .primary;
    try client.open(io, &loop, config);
    try loss_checks.change_server(&client, primary_port, standby_port);
    try client.close();
}

/// The primary is one of the endpoints, and the pool finds out which.
fn check_replicas(io: std.Io, config: *trompa.Config, ports: [replica_checks.replicas_count]u16) !void {
    const primary_port = config.endpoints[0].port;
    endpoints = @splat(config.endpoints[0]);
    endpoints[0].port = ports[0];
    endpoints[2].port = ports[1];
    config.endpoints = &endpoints;
    config.connection_age_ns = replica_checks.connection_age_ns;
    try replica_client.open(io, &loop, config);
    try replica_checks.run(&replica_client, primary_port, ports);
    try replica_client.close();
}
