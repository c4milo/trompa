//! Runs scenarios with both streams cut, ended and changed at places that a seed chooses. The fuzzer runs
//! the same seeds for longer (`tools/fuzz.zig`).
const std = @import("std");
const testing = std.testing;
const link_module = @import("connection_link.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const sim = @import("sim");
const tls_fixtures = @import("tls_fixtures.zig");
const wire = @import("wire");
const Link = link_module.Link;
const Options = link_module.Options;
pub const Fixture = tls_fixtures.Fixture;

const seeds: u64 = 2_000;
/// A stream of a scenario is no longer than this, but for the long rows. TLS adds a handshake.
const stream_bytes: usize = 1_500;
const tls_stream_bytes: usize = 4_000;
/// A handshake takes longer than the rest of a seed, so one seed of this many has one.
const seeds_for_each_handshake: usize = 20;
const interruptions = [_][]const u8{ "", wire.fixtures.notification_response, wire.fixtures.notice_response };

/// The next number of the seed's own sequence, below `bound`.
fn draw(state: *u64, bound: usize) usize {
    state.* = std.hash.int(state.* +% std.math.maxInt(u32));
    return @intCast(state.* % bound);
}

fn draw_bool(state: *u64) bool {
    return draw(state, std.math.maxInt(u8)) > std.math.maxInt(i8);
}

fn draw_stream(state: *u64, bytes: usize) sim.Stream {
    const ends = draw_bool(state);
    return .{ .seed = draw(state, std.math.maxInt(u32)), .end_at = if (ends) draw(state, bytes) else null };
}

fn draw_changes(state: *u64, bytes: usize) [limits.changes_max]Options.Change {
    var changes: [limits.changes_max]Options.Change = undefined;
    for (&changes) |*change| {
        change.* = .{ .at = draw(state, bytes), .with = @intCast(draw(state, std.math.maxInt(u8))) };
    }
    return changes;
}

/// What a seed does to both streams. `changes` must outlive the options.
fn draw_options(state: *u64, changes: *[limits.changes_max]Options.Change, fixture: *const Fixture) Options {
    const is_secure = draw(state, seeds_for_each_handshake) == 0;
    const bytes = if (is_secure) tls_stream_bytes else stream_bytes;
    changes.* = draw_changes(state, bytes);
    const is_changed = draw_bool(state);
    const logs_in = draw_bool(state);
    return .{
        .to_server = draw_stream(state, bytes),
        .to_client = draw_stream(state, bytes),
        .server = .{
            .interruption = interruptions[draw(state, interruptions.len)],
            .login = if (logs_in) .{ .password = "pencil" } else null,
        },
        .login = if (logs_in) .{ .password = "pencil" } else null,
        .is_pipelined = draw_bool(state),
        .is_sent_late = draw_bool(state),
        .hears_notices = draw_bool(state),
        .tls = if (is_secure) fixture.options() else null,
        .changes = if (is_changed) changes else &.{},
    };
}

/// Fails when a request says something false, ends twice or stays open.
pub fn run_seed(seed: u64, fixture: *const Fixture) !void {
    var state = std.hash.int(seed +% 1);
    const scenario = &fixtures.scenarios[draw(&state, fixtures.scenarios.len)];
    errdefer std.debug.print("the seed is {d}: {s}\n", .{ seed, scenario.name });
    var changes: [limits.changes_max]Options.Change = undefined;
    const options = draw_options(&state, &changes, fixture);
    const is_changed = options.changes.len > 0;
    var link: Link = undefined;
    link.run(scenario, &options) catch |err| {
        // A length that grew makes the connection wait for bytes that never come.
        return if (is_changed and err == error.Stuck) {} else err;
    };
    if (link.closed != null) try testing.expectEqual(link.submitted, link.ended);
    if (!is_changed) try link.check_claims();
}

test "no request says something false when both streams are cut at random" {
    var fixture: Fixture = undefined;
    try fixture.load(.good, .web);
    for (0..seeds) |seed| try run_seed(seed, &fixture);
}
