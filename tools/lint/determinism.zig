//! determinism: the caller passes the time and the entropy (CLAUDE.md, non-negotiable 3). So the same
//! bytes, times and entropy give the same output on each host and in each build mode.
//!
//! The rule reads each Zig file under `src/`. It reports a chain that starts with `std.time` or
//! `std.Random`. The nonce of SCRAM, the random part of a backoff and the TLS random bytes all come
//! from the caller (docs/design.md §10).
//!
//! The rule reports each name of `std.time`, its unit constants too. A duration has its name in a
//! `limits.zig` or a `constants.zig`, with the arithmetic in its comment. The entropy of the system is
//! in `std.Io` and `std.posix`, which the io rule forbids.
//!
//! The rule is pepegrillo's `forbidden_references`. This file holds trompa's configuration of it, and
//! the fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const forbidden_references = lint.rules.forbidden_references;

/// The clock, and the generators of random numbers.
const forbidden_prefixes = [_][]const u8{ "std.time", "std.Random" };

// A name that Zig moved or removed would make its entry check nothing, and a clean tree would still
// pass. So the build fails here, and names the entry.
comptime {
    lint.assert_all_resolve(std, "std", &forbidden_prefixes);
}

const reason = "time is a caller-supplied parameter and entropy is a caller-supplied seed" ++
    " (non-negotiable 3)";

pub const config: forbidden_references.Config = .{
    .name = "determinism",
    .scope = .{ .extensions = &.{lint.paths.zig_extension}, .include_directories = &.{"src"} },
    .prefixes = &forbidden_prefixes,
    .reason = reason,
};

const Rule = forbidden_references.Rule(config);
pub const name = Rule.name;
pub const check = Rule.check;

// Tests. Each fixture pins one shape from the header.

const testing = std.testing;
const harness = lint.harness;

test "determinism flags the clock and both random sources" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/pool/pool.zig",
        \\const std = @import("std");
        \\pub fn backoff() u16 {
        \\    _ = std.time.nanoTimestamp();
        \\    return std.Random.int(u16);
        \\}
        \\
    );
    try harness.expect_messages(findings, &.{
        "reference to std.time.nanoTimestamp: " ++ reason,
        "reference to std.Random.int: " ++ reason,
    });
}

test "determinism flags a unit constant too, because a duration is a named limit" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/core/constants.zig",
        \\const std = @import("std");
        \\pub const timeout_ns_default = 5 * std.time.ns_per_s;
        \\
    );
    try harness.expect_messages(findings, &.{"reference to std.time.ns_per_s: " ++ reason});
}
