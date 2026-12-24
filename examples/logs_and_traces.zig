//! What the client says of its connections and of each request, for the log and the traces of a program. This one
//! prints its log, and records a span of OpenTelemetry for each query with `stdx.trace`. The names of the attributes
//! are those of OpenTelemetry for PostgreSQL.
const std = @import("std");
const rotor = @import("rotor");
const trace = @import("stdx").trace;
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");
const log = std.log.scoped(.trompa);

const ReadUser = trompa.Statement(
    "SELECT email FROM users WHERE id = $1",
    struct { id: trompa.Uuid },
    struct { email: []const u8 },
);

const Client = trompa_rotor.Client(.{ .statements = &.{ReadUser}, .connections = 1, .requests = 4 });

const user_id: trompa.Uuid = .{ .bytes = @splat(0) };

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

/// A span has a name that says what the query does, and no value of the caller.
const ReadUserSpan = trace.Span(.{ .scope = .{ .name = "logs_and_traces" }, .name = "SELECT users", .kind = .client });

/// The spans that wait until the program sends them.
var span_storage: [16 * 1024]u8 align(trace.constants.record_align) = undefined;
var tracer: trace.Tracer = undefined;
/// The body of one request to a collector, which stores the spans and shows them.
var request_body: [16 * 1024]u8 = undefined;
var resource_buffer: [256]u8 = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    start_tracer(init.io);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });

    _ = try client.submit(ReadUser, .{ .id = user_id }, .{ .timeout = .fromSeconds(5) });
    while (try client.wait()) |event| {
        write_log();
        switch (event.kind) {
            // The caller of the request reads its rows here.
            .rows => {},
            .done => |done| record_span(done.span, null),
            .failed => |failure| record_span(failure.span, &failure),
            // The other events are those of a COPY and of a channel.
            else => unreachable,
        }
    }
    try client.finish();
    write_log();

    // A server does this once in some seconds, on a thread of its own.
    const resource = try trace.encode_resource(&resource_buffer, .{ .@"service.name" = "shop" });
    var batch: trace.Batch = undefined;
    try batch.init(&request_body, resource);
    _ = batch.take(&tracer);
    // Your HTTP client sends these bytes to the path /v1/traces of the collector, as application/x-protobuf.
    if (batch.finish()) |body| std.debug.print("{d} bytes of spans for the collector\n", .{body.len});
}

fn start_tracer(io: std.Io) void {
    var random: [trace.constants.random_len]u8 = undefined;
    io.random(&random);
    // The times of a request are on the clock that never jumps, and a trace has the time of day.
    const unix_offset = std.Io.Clock.real.now(io).nanoseconds - std.Io.Clock.awake.now(io).nanoseconds;
    tracer.init(&span_storage, &random, &.{ .sampling = .always, .unix_offset = @intCast(unix_offset) });
}

/// Writes each entry that waits. An entry says what happened to a connection, and `{f}` writes no value of a table.
fn write_log() void {
    while (client.take_log()) |entry| switch (entry.level()) {
        .err, .warn => log.warn("{f}", .{entry}),
        .info, .debug => log.info("{f}", .{entry}),
    };
}

/// Records the span of a request that has ended. Its SQL holds `$1` where a parameter was, so it holds no value of the caller.
fn record_span(timing: *const trompa.Span, failure: ?*const trompa.Failure) void {
    const server_error = if (failure) |failed| failed.server else null;
    const sqlstate = if (server_error) |server| server.sqlstate.to_text() else null;
    // In a server, the parent is the span of the call that needs the query. This program has none.
    var span: ReadUserSpan = .start(&tracer, null, timing.submitted_ns);
    span.end(&.{ .time = timing.ended_ns, .status = if (failure == null) .unset else .err }, .{
        .@"db.system.name" = "postgresql",
        .@"db.query.text" = timing.sql,
        .@"server.address" = if (timing.endpoint) |index| settings.config.endpoints[index].certificate_name() else null,
        .@"error.type" = if (failure) |failed| @tagName(failed.cause) else null,
        .@"db.response.status_code" = if (sqlstate) |*text| @as([]const u8, text) else null,
        // How long the request waited for a connection.
        .@"shop.waited_ns" = if (timing.sent_ns) |sent_ns| sent_ns - timing.submitted_ns else null,
    });
}
