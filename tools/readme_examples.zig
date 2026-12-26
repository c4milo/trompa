//! Holds the Zig code of the README to the programs that `zig build test` builds. Each `zig` block of `README.md` is
//! an excerpt of one file of `examples/`: each of its lines is a line of that file, word for word and in the same
//! order. A block can leave lines out, and it adds none. So the README shows no code that stopped compiling.
//!
//! The tool follows rotor's `tools/readme_examples.zig`. The build gives it each file as an import, so a change to one
//! of them runs the test again.
const std = @import("std");

const readme = @embedFile("README.md");

const examples = [_][]const u8{
    @embedFile("examples/answer_later.zig"),
    @embedFile("examples/certificate_login.zig"),
    @embedFile("examples/common.zig"),
    @embedFile("examples/compare_and_swap.zig"),
    @embedFile("examples/follow_changes.zig"),
    @embedFile("examples/job_queue.zig"),
    @embedFile("examples/load_items.zig"),
    @embedFile("examples/logs_and_traces.zig"),
    @embedFile("examples/nearest_shops.zig"),
    @embedFile("examples/one_query.zig"),
    @embedFile("examples/order_with_coupon.zig"),
    @embedFile("examples/attached_client.zig"),
    @embedFile("examples/read_from_replica.zig"),
    @embedFile("examples/run_migrations.zig"),
    @embedFile("examples/token_login.zig"),
    @embedFile("examples/consumer/build.zig"),
};

const fence_open = "```zig\n";
const fence_close = "\n```";

/// The least count of blocks. A test that finds no block checks nothing.
const blocks_min: usize = 3;

/// Whether each line of `block` that is not blank is a line of `program`, in the same order. The spaces around a line
/// do not count, because a block can show the lines of a function without the function.
fn is_excerpt(block: []const u8, program: []const u8) bool {
    var program_lines = std.mem.splitScalar(u8, program, '\n');
    var block_lines = std.mem.splitScalar(u8, block, '\n');
    while (block_lines.next()) |line| {
        const text = std.mem.trim(u8, line, " ");
        if (text.len == 0) continue;
        if (!skip_to(&program_lines, text)) return false;
    }
    return true;
}

fn skip_to(lines: *std.mem.SplitIterator(u8, .scalar), text: []const u8) bool {
    while (lines.next()) |line| {
        if (std.mem.eql(u8, std.mem.trim(u8, line, " "), text)) return true;
    }
    return false;
}

fn has_source(block: []const u8) bool {
    for (examples) |example| if (is_excerpt(block, example)) return true;
    return false;
}

test "each Zig block of the README is an excerpt of an example" {
    var blocks: usize = 0;
    var parts = std.mem.splitSequence(u8, readme, fence_open);
    _ = parts.next();
    while (parts.next()) |part| {
        const end = std.mem.indexOf(u8, part, fence_close) orelse return error.UnclosedBlock;
        if (!has_source(part[0..end])) {
            std.debug.print("this block is no excerpt of a file of examples/:\n{s}\n", .{part[0..end]});
            return error.BlockMatchesNoExample;
        }
        blocks += 1;
    }
    try std.testing.expect(blocks >= blocks_min);
}

test "an excerpt keeps the order of its lines, and adds none" {
    const program = "a\n  b\nc\nd\n";
    try std.testing.expect(is_excerpt("a\n\nc", program));
    try std.testing.expect(is_excerpt("b\n  d", program));
    try std.testing.expect(!is_excerpt("c\na", program));
    try std.testing.expect(!is_excerpt("a\ne", program));
    try std.testing.expect(!is_excerpt("a\nx", "a\nxy\n"));
}
