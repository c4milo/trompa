//! `zig build verify`: sapo's proofs of spec/sapo, under the model checker CBMC (docs/design.md §13).
//! `zig build verify -- <text>` proves only the proofs whose names hold the text. The step is not in
//! `zig build test`.
const std = @import("std");
const modules = @import("modules.zig");

/// The most seconds for one proof. A proof that needs more has a bound that is too large.
const proof_seconds_max: u32 = 300;

/// Adds the step. `asking_build_zig` is trompa's build.zig, whose manifest names sapo.
pub fn add(b: *std.Build, comptime asking_build_zig: type, graph: modules.Graph) void {
    const step = b.step("verify", "Prove the sapo proofs of spec/sapo");
    const sapo_build = b.lazyImport(asking_build_zig, "sapo") orelse return;
    const sapo = b.lazyDependency("sapo", .{}) orelse return;
    const proof_files = [_][]const u8{ "spec/sapo/core_proofs.zig", "spec/sapo/wire_proofs.zig", "spec/sapo/value_proofs.zig", "spec/sapo/scram_proofs.zig", "spec/sapo/connection_proofs.zig" };
    for (proof_files) |proof_file| {
        const run = sapo_build.add_proofs(b, sapo, .{
            .root_source_file = b.path(proof_file),
            .imports = &.{
                .{ .name = "core", .module = graph.core },
                .{ .name = "wire", .module = graph.wire },
                .{ .name = "value", .module = graph.value },
                .{ .name = "scram", .module = graph.scram },
                .{ .name = "connection", .module = graph.connection },
            },
            .timeout_seconds = proof_seconds_max,
        });
        step.dependOn(&run.step);
    }
}
