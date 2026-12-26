//! trompa lint: the rules of CLAUDE.md that a parser and a line scanner can check. Each rule has a file
//! under `tools/lint/`.
//!
//! `zig build lint` runs each rule. `--rule NAME` runs one rule by hand.
//!
//! The driver is pepegrillo's. It walks each path and gives each file to each rule. It prints one line
//! for each finding, in the shape of the Zig compiler's errors:
//!
//!     path:line:column: error: [rule-name] message
//!
//! Each rule but typed-constants is pepegrillo's, and its file here configures it. The tool is never
//! linked into the library, so it may allocate and read files.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

/// Each rule. A rule exports a `name` and a `check(context, file)`.
const rules = .{
    @import("heap.zig"),
    @import("io.zig"),
    @import("determinism.zig"),
    @import("unbounded_loop.zig"),
    @import("relative_import.zig"),
    @import("markdown.zig"),
    @import("file_length.zig"),
    @import("magic_numbers.zig"),
    @import("defer_order.zig"),
    @import("unreleased_acquire.zig"),
    @import("global_state.zig"),
    @import("typed_constants.zig"),
    @import("standard_terms.zig"),
};

const Linter = pepegrillo.lint.Linter(rules);

pub fn main(init: std.process.Init) !void {
    return Linter.main(init);
}

// Tests. The rules carry their own, and pepegrillo tests the driver.

const testing = std.testing;

test "the registered rules are exactly the rules CLAUDE.md names" {
    const expected = [_][]const u8{
        "heap",
        "io",
        "determinism",
        "unbounded-loop",
        "relative-import",
        "markdown",
        "file-length",
        "magic-numbers",
        "defer-order",
        "unreleased-acquire",
        "global-state",
        "typed-constants",
        "standard-terms",
    };
    try testing.expectEqual(expected.len, Linter.count);
    inline for (rules, 0..) |rule, index| {
        try testing.expectEqualStrings(expected[index], rule.name);
        try testing.expectEqual(index, Linter.rule_index_of(rule.name).?);
    }
}

test {
    inline for (rules) |rule| _ = rule;
}
