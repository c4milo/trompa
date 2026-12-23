//! The checks of the commit messages: `zig build lint-commits`, `zig build install-commit-lint`,
//! `zig build hooks` and `zig build hook-check`. The rules are those of CLAUDE.md (Commits).
const std = @import("std");

/// The commits that `zig build lint-commits` checks.
const commit_range = "origin/main..HEAD";

/// The directory that `zig build hooks` gives to git.
const hooks_directory = ".githooks";

/// The hook: a copy of pepegrillo's.
const pre_push_hook = hooks_directory ++ "/pre-push";

/// `zig build lint-commits`. It is not in `zig build test`, because the messages are a property of
/// the history and not of the code. It installs the linter that it ran, so the hook runs that one.
pub fn add_lint(b: *std.Build, tool: *std.Build.Module) void {
    const linter = b.addExecutable(.{ .name = "commit_lint", .root_module = tool });
    const install = b.addInstallArtifact(linter, .{});
    b.step("install-commit-lint", "Install the commit-message linter alone").dependOn(&install.step);
    const run = b.addRunArtifact(linter);
    run.addArgs(&.{ "--range", commit_range });
    const step = b.step("lint-commits", "Check the commit messages that this branch adds");
    step.dependOn(&run.step);
    step.dependOn(&install.step);
}

/// `zig build hooks`: git runs the hooks of this repository from then on.
pub fn add_hooks(b: *std.Build) void {
    const run = b.addSystemCommand(&.{ "git", "config", "core.hooksPath", hooks_directory });
    b.step("hooks", "Point this clone's core.hooksPath at " ++ hooks_directory).dependOn(&run.step);
}

/// `zig build hook-check`: the hook is the one of the pinned pepegrillo, byte for byte.
pub fn add_hook_check(b: *std.Build, pepegrillo: *std.Build.Dependency) *std.Build.Step {
    const compare = b.addSystemCommand(&.{"cmp"});
    compare.addFileArg(pepegrillo.path("hooks/pre-push"));
    compare.addFileArg(b.path(pre_push_hook));
    const step = b.step("hook-check", "Require " ++ pre_push_hook ++ " to match pepegrillo's hooks/pre-push");
    step.dependOn(&compare.step);
    return step;
}
