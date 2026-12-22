//! The commit-message linter, for the rules of CLAUDE.md (Commits). It reads messages out of git or out
//! of a file, prints one line for each finding, and changes nothing.
//!
//!     zig build lint-commits            # the commits that this branch adds to origin/main
//!     zig-out/bin/commit_lint --range REV [REV...]
//!     zig-out/bin/commit_lint --message PATH
//!
//! The linter is pepegrillo's. This file holds trompa's configuration of it.
//!
//! It exits with 0 when no rule was broken, with 1 when one was, and with 2 when it could not run.
//! `.githooks/pre-push` reads the difference.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

/// The scopes that CLAUDE.md names: each module of docs/design.md §3, and the directories of code
/// beside them.
pub const module_scopes = [_][]const u8{
    "core", "wire", "value", "scram", "tls", "connection", "pool", "sim", "io", "bench", "examples",
};

/// First words that describe the commit instead of commanding it.
const third_person_forms = [_][]const u8{
    "adds",    "fixes", "updates", "removes", "implements", "splits",
    "renames", "moves", "makes",   "drops",   "lands",      "keeps",
};

/// Commands that end in `ed` or `ing`. The linter would refuse them by their last letters.
const imperative_exceptions = [_][]const u8{
    "bring",  "embed", "seed", "speed", "feed", "exceed", "proceed", "succeed", "shed", "ring",
    "string",
};

pub const config: pepegrillo.commit.Config = .{
    .scope_admits_digits = false,
    .known_scopes = &module_scopes,
    .unknown_scope_reason = "is not a module of the graph",
    .third_person_forms = &third_person_forms,
    .imperative_exceptions = &imperative_exceptions,
};

pub fn main(init: std.process.Init) !void {
    return pepegrillo.commit.main(init, config);
}

// Tests. pepegrillo tests the rules; these pin trompa's configuration of them.

const testing = std.testing;
const commit = pepegrillo.commit;

/// Lints `text` under trompa's configuration and checks each finding, in order, as
/// `severity: rule: message`.
fn expect_findings(text: []const u8, expected: []const []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var findings: commit.Findings = .{ .arena = arena, .findings_max = config.findings_max };
    try commit.lint_message_text(arena, config, &findings, "message", text);
    try testing.expectEqual(expected.len, findings.items.items.len);
    for (findings.items.items, expected) |finding, wanted| {
        const line = try std.fmt.allocPrint(arena, "{s}: {s}: {s}", .{
            finding.severity.text(), finding.rule, finding.message,
        });
        try testing.expectEqualStrings(wanted, line);
    }
}

test "every scope CLAUDE.md names passes" {
    // Written out rather than read from `module_scopes`, so a scope dropped from that list fails.
    const scopes = [_][]const u8{
        "core", "wire", "value", "scram", "tls", "connection", "pool", "sim", "io", "bench", "examples",
    };
    try testing.expectEqual(scopes.len, module_scopes.len);
    for (scopes) |scope| {
        var buffer: [96]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "feat({s}): add the row reader\n", .{scope});
        try expect_findings(text, &.{});
    }
}

test "a well-formed scope the graph does not name draws a warning" {
    try expect_findings("refactor(lookup): split the send path\n", &.{
        "warning: scope-known: the scope \"lookup\" is not a module of the graph" ++
            " (core, wire, value, scram, tls, connection, pool, sim, io, bench, examples)",
    });
}

test "a third-person subject is refused" {
    try expect_findings("feat: adds the row reader\n", &.{
        "error: subject-description: \"adds\" is a third-person form, not imperative",
    });
}

test "a command whose spelling ends in ed passes" {
    try expect_findings("test(wire): seed the fuzz corpus\n", &.{});
}
