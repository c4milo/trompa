//! io: the core owns no I/O (CLAUDE.md, non-negotiable 1). It has no socket, file, thread or timer.
//! The pool asks for each connect, receive and send with a value, and the caller moves the bytes.
//!
//! The rule reads each Zig file under `src/`. It reports a chain that starts with one of
//! `forbidden_prefixes`. `io/` holds the driver on rotor, and it may open a socket.
//!
//! The rule reads what a file names. The module graph bounds what a file can reach through a module.
//!
//! The rule is pepegrillo's `forbidden_references`. This file holds trompa's configuration of it, and
//! the fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const forbidden_references = lint.rules.forbidden_references;

/// Each way to reach the host: system calls, files, threads, processes, and the `std.Io` interface
/// that each blocking call takes. The network is there too, as `std.Io.net`.
const forbidden_prefixes = [_][]const u8{
    "std.posix",
    "std.fs",
    "std.Thread",
    "std.Io",
    "std.process",
};

// A name that Zig moved or removed would make its entry check nothing, and a clean tree would still
// pass. So the build fails here, and names the entry.
comptime {
    lint.assert_all_resolve(std, "std", &forbidden_prefixes);
}

const reason = "trompa owns no socket and makes no system call; the caller does the I/O" ++
    " (non-negotiable 1)";

pub const config: forbidden_references.Config = .{
    .name = "io",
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

test "io flags every way of reaching the host" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/pool/pool.zig",
        \\const std = @import("std");
        \\pub fn send() void {
        \\    _ = std.posix.socket;
        \\    _ = std.Io.net.Address;
        \\    _ = std.Io.Reader;
        \\}
        \\
    );
    try harness.expect_messages(findings, &.{
        "reference to std.posix.socket: " ++ reason,
        "reference to std.Io.net.Address: " ++ reason,
        "reference to std.Io.Reader: " ++ reason,
    });
}

test "io leaves the driver and the examples alone, because a socket belongs there" {
    try testing.expect(!config.scope.applies("examples/one_query.zig"));
    try testing.expect(config.scope.applies("src/pool/pool.zig"));
}
