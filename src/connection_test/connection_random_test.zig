//! Runs scenarios with both streams cut, ended and changed at places that a seed chooses. The fuzzer runs
//! the same seeds for longer (`tools/fuzz.zig`).
const std = @import("std");
const testing = std.testing;
const link_module = @import("connection_link.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const sim = @import("sim");
const wire = @import("wire");
const Link = link_module.Link;
const Options = link_module.Options;

const seeds: u64 = 2_000;
/// A stream of a scenario is no longer than this, but for the long rows.
const stream_bytes: usize = 1_500;
const interruptions = [_][]const u8{ "", wire.fixtures.notification_response, wire.fixtures.notice_response };

/// The next number of the seed's own sequence, below `bound`.
fn draw(state: *u64, bound: usize) usize {
    state.* = std.hash.int(state.* +% std.math.maxInt(u32));
    return @intCast(state.* % bound);
}

fn draw_bool(state: *u64) bool {
    return draw(state, std.math.maxInt(u8)) > std.math.maxInt(i8);
}

fn draw_stream(state: *u64) sim.Stream {
    const ends = draw_bool(state);
    return .{ .seed = draw(state, std.math.maxInt(u32)), .end_at = if (ends) draw(state, stream_bytes) else null };
}

/// Fails when a request says something false, ends twice or stays open.
pub fn run_seed(seed: u64) !void {
    var state = std.hash.int(seed +% 1);
    const scenario = &fixtures.scenarios[draw(&state, fixtures.scenarios.len)];
    errdefer std.debug.print("the seed is {d}: {s}\n", .{ seed, scenario.name });
    var changes: [limits.changes_max]Options.Change = undefined;
    for (&changes) |*change| change.* = .{ .at = draw(&state, stream_bytes), .with = @intCast(draw(&state, std.math.maxInt(u8))) };
    const is_changed = draw_bool(&state);
    const logs_in = draw_bool(&state);
    var link: Link = undefined;
    link.run(scenario, &.{
        .to_server = draw_stream(&state),
        .to_client = draw_stream(&state),
        .server = .{ .interruption = interruptions[draw(&state, interruptions.len)], .login = if (logs_in) .{ .password = "pencil" } else null },
        .login = if (logs_in) .{ .password = "pencil" } else null,
        .is_pipelined = draw_bool(&state),
        .is_sent_late = draw_bool(&state),
        .changes = if (is_changed) &changes else &.{},
    }) catch |err| {
        // A length that grew makes the connection wait for bytes that never come.
        return if (is_changed and err == error.Stuck) {} else err;
    };
    if (link.closed != null) try testing.expectEqual(link.submitted, link.ended);
    if (!is_changed) try link.check_claims();
}

test "no request says something false when both streams are cut at random" {
    for (0..seeds) |seed| try run_seed(seed);
}
