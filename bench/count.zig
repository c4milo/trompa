//! What `zig build instructions` counts: one case of the benchmark, set up once and then run a number of times.
//!
//!     count <case> <rounds>
const std = @import("std");
const cases = @import("cases.zig");
const Program = @import("program.zig").Program;

const status_usage: u8 = 2;

var program: Program = undefined;

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    if (arguments.len != 3) usage();
    const rounds = std.fmt.parseInt(u64, arguments[2], 10) catch usage();
    for (&cases.all) |*case| {
        if (!std.mem.eql(u8, case.name, arguments[1])) continue;
        case.setup(&program);
        for (0..rounds) |_| case.run(&program);
        return;
    }
    usage();
}

fn usage() noreturn {
    std.debug.print("usage: count <case> <rounds>. The cases:", .{});
    for (&cases.all) |*case| std.debug.print(" {s}", .{case.name});
    std.debug.print("\n", .{});
    std.process.exit(status_usage);
}
