//! What the client says of its connections and of each request, for the log and the traces of a program. This one
//! prints both. A program with a tracer gives the same values to that. The names of the attributes are those of
//! OpenTelemetry for PostgreSQL.
const std = @import("std");
const rotor = @import("rotor");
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

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });

    _ = try client.submit(ReadUser, .{ .id = user_id }, .{ .timeout = .fromSeconds(5) });
    while (try client.wait()) |event| {
        write_log();
        switch (event.kind) {
            // The caller of the request reads its rows here.
            .rows => {},
            .done => |done| write_span(init.io, done.span, null),
            .failed => |failure| write_span(init.io, failure.span, &failure),
            // The other events are those of a COPY and of a channel.
            else => unreachable,
        }
    }
    try client.finish();
    write_log();
}

/// Writes each entry that waits. An entry says what happened to a connection, and `{f}` writes no value of a table.
fn write_log() void {
    while (client.take_log()) |entry| switch (entry.level()) {
        .err, .warn => log.warn("{f}", .{entry}),
        .info, .debug => log.info("{f}", .{entry}),
    };
}

/// Writes one span of a trace. Its SQL holds `$1` where a parameter was, so it holds no value of the caller.
fn write_span(io: std.Io, span: *const trompa.Span, failure: ?*const trompa.Failure) void {
    // The times of a span are on the clock that never jumps, and a trace has the time of day.
    const unix_ns = std.Io.Clock.real.now(io).nanoseconds - std.Io.Clock.awake.now(io).nanoseconds;
    std.debug.print("span from {d} to {d}\n", .{ unix_ns + span.submitted_ns, unix_ns + span.ended_ns });
    std.debug.print("  db.system.name = postgresql\n  db.query.text = {s}\n", .{span.sql});
    if (span.endpoint) |index| std.debug.print("  server.address = {s}\n", .{settings.config.endpoints[index].certificate_name() orelse "unknown"});
    // How long the request waited for a connection, and how long the server took for its first answer.
    if (span.sent_ns) |sent_ns| {
        std.debug.print("  waited for {d} ns\n", .{sent_ns - span.submitted_ns});
        if (span.answered_ns) |answered_ns| std.debug.print("  answered after {d} ns\n", .{answered_ns - sent_ns});
    }
    const failed = failure orelse return;
    const server = failed.server orelse return std.debug.print("  error.type = {t}\n", .{failed.cause});
    std.debug.print("  error.type = {0s}\n  db.response.status_code = {0s}\n", .{&server.sqlstate.to_text()});
}
