//! What gives a program its passwords and its tokens, and what the servers of its network take. A random program changes
//! both, and gives a wrong one now and then.
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const Draw = @import("draw.zig").Draw;
const LogCheck = @import("log_check.zig").LogCheck;
const Network = @import("network.zig").Network;

const never: u64 = std.math.maxInt(u64);
const texts = [_][]const u8{ "pencil", "Brush", "chalk-3" };
const wrong: []const u8 = "expired";

pub const Kind = enum { fixed_password, asked_password, oauth, password_in_clear_text };

pub const Source = struct {
    kind: Kind = .fixed_password,
    /// What the servers take, by its place in `texts`.
    current: usize = 0,
    /// Whether the pool asked, and has no answer.
    is_wanted: bool = false,
    /// How long the last answer is good. Before the first one, the pool has a reason to ask.
    valid_until_ns: u64 = 0,
    /// The logins that the servers had refused when the program answered last.
    refusals: usize = 0,

    pub fn draw_kind(self: *Source, draw: *Draw) void {
        const kinds = std.enums.values(Kind);
        self.kind = kinds[draw.below(kinds.len)];
    }

    /// Changes a configuration that has TLS.
    pub fn configure(self: *const Source, config: *pool_module.Config) void {
        config.auth = switch (self.kind) {
            .fixed_password => .{ .scram = .{ .password = texts[0], .iterations_min = 1 } },
            .asked_password => .{ .scram = .{ .password = null, .iterations_min = 1 } },
            .oauth => .{ .token = .{ .form = .oauth } },
            .password_in_clear_text => .{ .token = .{ .form = .password_in_clear_text } },
        };
    }

    /// Makes each server take the current one.
    pub fn serve(self: *const Source, network: *Network) void {
        const text = texts[self.current];
        for (&network.hosts) |*host| {
            host.options.login = null;
            host.options.token = null;
            switch (self.kind) {
                .fixed_password, .asked_password => host.options.login = .{ .password = text },
                .oauth => host.options.token = .{ .form = .oauth, .text = text },
                .password_in_clear_text => host.options.token = .{ .form = .password, .text = text },
            }
        }
    }

    /// The pool asks once, and only when it has no credential or the one that it has is no good.
    pub fn take_wanted(self: *Source, log: *const LogCheck, now_ns: u64) !void {
        try testing.expect(self.kind != .fixed_password and !self.is_wanted);
        try testing.expect(now_ns >= self.valid_until_ns or log.refused_logins > self.refusals);
        self.is_wanted = true;
    }

    /// One thing that happens to the credential of a random program, now and then.
    pub fn act(self: *Source, pool: anytype, network: *Network, draw: *Draw, log: *const LogCheck) !void {
        if (self.kind == .fixed_password) return;
        if (draw.once_in(constants.some)) {
            self.current = draw.below(texts.len);
            self.serve(network);
        }
        if (!draw.once_in(if (self.is_wanted) constants.few else constants.some)) return;
        const text = if (draw.once_in(constants.few)) wrong else texts[self.current];
        try self.give(pool, text, if (draw.flip()) null else network.now_ns + draw.below(limits.wait_ns_max), log);
    }

    /// Gives the pool what the servers take, when it waits for it.
    pub fn answer(self: *Source, pool: anytype, log: *const LogCheck) !void {
        if (self.is_wanted) try self.give(pool, texts[self.current], null, log);
    }

    fn give(self: *Source, pool: anytype, text: []const u8, valid_until_ns: ?u64, log: *const LogCheck) !void {
        if (self.kind == .asked_password) try pool.set_password(text) else try pool.set_token(text, valid_until_ns);
        self.is_wanted = false;
        self.valid_until_ns = if (self.kind == .asked_password) never else valid_until_ns orelse never;
        self.refusals = log.refused_logins;
    }
};
