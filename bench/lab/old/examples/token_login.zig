//! A login with a token in place of a password. Another program writes the token to a file and renews it there, as the
//! agent of an identity provider does. `PGTOKENFILE` names the file.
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
/// One byte more than the longest token, for the end of its line.
var token_text: [8193]u8 = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    const token_path = init.environ_map.get("PGTOKENFILE") orelse return error.NoTokenFile;

    var config = settings.config;
    config.auth = .{ .token = .{ .form = .oauth } };
    try client.init(.{ .io = init.io, .loop = &loop, .config = config });

    _ = try client.submit(ReadUser, .{ .id = try .parse(user_id) }, .{});
    while (try client.wait()) |event| switch (event.kind) {
        // The client needs a token for a new connection. This program answers at once. One that asks its provider over the
        // network calls `set_token` later, when it has the answer.
        .credential_wanted => {
            const text = try std.Io.Dir.cwd().readFile(init.io, token_path, &token_text);
            try client.set_token(std.mem.trimEnd(u8, text, "\n"), .{ .valid_for = .fromSeconds(15 * 60) });
        },
        .rows => |rows| while (try rows.next(ReadUser)) |row| std.debug.print("{s}\n", .{row.email}),
        .done => {},
        .failed => |failure| std.debug.print("failed: {t}\n", .{failure.cause}),
        else => unreachable,
    };
    try client.finish();
}
