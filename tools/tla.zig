//! The TLA+ models of spec/tla, checked by pepegrillo's TLC runner. The header of each configuration says whether
//! TLC must find that its properties hold or that one is violated.
//!
//! Run: `zig build tla`, or `zig build tla -- spec/tla/<model>/<configuration>.cfg` for one. It needs Java. It
//! fetches TLC once, or takes the file that `TLA2TOOLS_JAR` names, and checks its SHA-256 each time.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

const project: pepegrillo.tla.Config = .{
    // The last release that is no prerelease. The project publishes no digest for the file, so this one was computed
    // on 2026-12-22, and it is the one that colibri pins.
    .tlc_release = "v1.7.4",
    .tlc_sha256 = "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88",
};

pub fn main(init: std.process.Init) !void {
    return pepegrillo.tla.main(init, project);
}
