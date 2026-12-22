//! The score of cognitive complexity, which holds each function and each `test` block at 15 or less
//! (CLAUDE.md, Conventions). `zig build lint` runs it, and passes the threshold and the paths.
//!
//! The scorer is pepegrillo's. It prints one line for each function over the threshold:
//!
//!     path:line:column: error: [cognitive-complexity] name scored SCORE (max N)
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.complexity.main(init);
}
