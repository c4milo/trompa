//! A login with a certificate in place of a password. `PGSSLCERT` and `PGSSLKEY` name the files of the certificate and of
//! its key. Another program renews them there before their time is over, and this one reads them again.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const ReadUser = trompa.Statement("SELECT email FROM users WHERE id = $1", struct { id: trompa.Uuid }, struct { email: []const u8 });
const Client = trompa_rotor.Client(.{ .statements = &.{ReadUser}, .connections = 2, .requests = 4 });

const user_id = "00000000-0000-0000-0000-000000000001";

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);

    var config = settings.config;
    config.auth = .certificate;
    config.client_certificate = try settings.read_client_certificate(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = config });
    try print_user();

    // A program that runs for months does this when the files changed. The open connections stay, and each new one shows the
    // new certificate.
    if (try settings.read_client_certificate(init)) |renewed| try client.set_client_certificate(renewed);
    try print_user();
    try client.finish();
}

fn print_user() !void {
    _ = try client.submit(ReadUser, .{ .id = try .parse(user_id) }, .{});
    while (try client.wait()) |event| switch (event.kind) {
        .rows => |rows| while (try rows.next(ReadUser)) |row| std.debug.print("{s}\n", .{row.email}),
        .done => {},
        .failed => |failure| std.debug.print("failed: {t}\n", .{failure.cause}),
        else => unreachable,
    };
}
