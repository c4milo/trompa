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
var certificates_text: [32_768]u8 = undefined;
var key_text: [16_384]u8 = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);

    var config = settings.config;
    config.auth = .certificate;
    config.client_certificate = try read_certificate(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = config });
    try print_user();

    // A program that runs for months does this from time to time, such as each hour. The open connections stay, and each
    // new one shows the new certificate.
    try client.set_client_certificate(try read_certificate(init));
    try print_user();
    try client.finish();
}

/// The client copies both texts, so the next call can use the same memory.
fn read_certificate(init: std.process.Init) !trompa.ClientCertificate {
    const directory = std.Io.Dir.cwd();
    const certificates_path = init.environ_map.get("PGSSLCERT") orelse return error.NoCertificate;
    const key_path = init.environ_map.get("PGSSLKEY") orelse return error.NoKey;
    return .{
        .certificates = try directory.readFile(init.io, certificates_path, &certificates_text),
        .key = try directory.readFile(init.io, key_path, &key_text),
    };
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
