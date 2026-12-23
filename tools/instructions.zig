//! The instructions that each case of the benchmark takes, held to a file of counts by pepegrillo's counter. It counts
//! under valgrind's cachegrind, so it needs Linux and valgrind.
//!
//! The build makes this program twice, for the decodes and for the requests, because the counter checks about 20
//! cases at most before Zig ends the check. Each has its own file.
//!
//! A count is the same on a busy machine as on a quiet one, so it can hold a commit where a time cannot.
//!
//! Run: `zig build instructions`, or `zig build instructions-rewrite` to write the counts anew. The commit then says
//! why they moved.
const std = @import("std");
const cases = @import("cases");
const pepegrillo = @import("pepegrillo");
const group = @import("settings").group;

/// The runs of a case in one count. A long case has fewer.
const rounds_max: u64 = 1000;

const chosen = @field(cases, group);

const counted = list: {
    var found: [chosen.len]pepegrillo.instructions.Case = undefined;
    for (chosen, &found) |case, *entry| {
        entry.* = .{ .name = case.name, .arguments = &.{case.name}, .rounds = @min(case.iterations, rounds_max) };
    }
    const list = found;
    break :list list;
};

pub fn main(init: std.process.Init) !void {
    // A change of 2% fails.
    return pepegrillo.instructions.main(init, .{ .cases = &counted, .baseline = "bench/instructions_" ++ group ++ ".zon", .threshold_per_mille = 20 });
}
