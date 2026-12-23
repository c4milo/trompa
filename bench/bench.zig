//! `zig build bench`: the time that each case takes (docs/design.md §12). An argument picks the cases whose names
//! hold it.
//!
//! A sample runs a case many times between two reads of the clock. The table has the fastest sample, the median and
//! the slowest, for one run of the case. The fastest one has the least of the other work of the machine in it.
//!
//! A time says something of one machine alone. What holds a commit is the count of the instructions, which
//! `count.zig` runs.
const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const cases = @import("cases.zig");
const clock = @import("clock.zig");
const constants = @import("constants.zig");
const Case = @import("case.zig").Case;
const Program = @import("program.zig").Program;

var program: Program = undefined;

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    const wanted = if (arguments.len > 1) arguments[1] else "";
    std.debug.print("{t}, {t}, {t}, {s}: {d} samples, ns for one run\n\n", .{ builtin.mode, builtin.cpu.arch, builtin.os.tag, builtin.cpu.model.name, constants.samples_count });
    std.debug.print("{s:<20} {s:>14} {s:>14} {s:>14}\n", .{ "case", "fastest", "median", "slowest" });
    comptime for (cases.all) |case| assert(case.name.len <= constants.name_columns);
    settle();
    for (&cases.all) |*case| {
        if (std.mem.indexOf(u8, case.name, wanted) == null) continue;
        const summary = measure(case);
        std.debug.print("{s:<20}", .{case.name});
        for ([_]u64{ summary.fastest_ps, summary.median_ps, summary.slowest_ps }) |ps| {
            std.debug.print(" {d:>10}.{d:0>3}", .{ ps / constants.picoseconds_per_nanosecond, ps % constants.picoseconds_per_nanosecond });
        }
        std.debug.print("\n", .{});
    }
}

/// Spins, so that the clock of the processor is up and the work before this one is over.
fn settle() void {
    const start = clock.now_ns();
    var spins: u64 = 0;
    while (clock.now_ns() - start < constants.settle_ns) spins += 1;
    std.mem.doNotOptimizeAway(spins);
}

const Summary = struct { fastest_ps: u64, median_ps: u64, slowest_ps: u64 };

fn measure(case: *const Case) Summary {
    case.setup(&program);
    _ = sample(case);
    var samples: [constants.samples_count]u64 = undefined;
    for (&samples) |*ps| ps.* = sample(case);
    return summarize(&samples);
}

/// Sorts the samples.
fn summarize(samples: *[constants.samples_count]u64) Summary {
    std.sort.insertion(u64, samples, {}, std.sort.asc(u64));
    return .{ .fastest_ps = samples[0], .median_ps = samples[samples.len / 2], .slowest_ps = samples[samples.len - 1] };
}

/// The picoseconds of one run, from many.
fn sample(case: *const Case) u64 {
    assert(case.iterations > 0);
    const start = clock.now_ns();
    for (0..case.iterations) |_| case.run(&program);
    return (clock.now_ns() - start) * constants.picoseconds_per_nanosecond / case.iterations;
}

test {
    _ = cases;
    _ = clock;
}

test "the median is the middle of the samples, whatever their order" {
    var samples: [constants.samples_count]u64 = undefined;
    for (&samples, 0..) |*ps, index| ps.* = samples.len - index;
    const summary = summarize(&samples);
    try std.testing.expectEqual(Summary{ .fastest_ps = 1, .median_ps = 11, .slowest_ps = 21 }, summary);
}
