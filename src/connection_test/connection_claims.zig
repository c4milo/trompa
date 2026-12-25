//! Compares what the requests of a scenario say of their changes with the database of the simulated server.
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const Link = @import("connection_link.zig").Link;

/// Fails when a request says that its change is in the database, or that it is not, and that is false.
pub fn check(link: *const Link) !void {
    try testing.expectEqual(null, link.server.violation);
    try testing.expectEqual(link.submitted, link.ended);
    for (0..link.submitted) |index| {
        const claimed = claim_of(link, index);
        if (claimed == .unknown) continue;
        const changes = if (claimed == .committed) sum(link, index, false) else 0;
        try testing.expectEqual(changes, sum(link, index, true));
    }
}

/// What the program can say of a request. A statement of a transaction has the outcome of the commit, unless its
/// transaction went back to a savepoint before it.
fn claim_of(link: *const Link, index: usize) core.Outcome {
    const outcome = link.results[index].outcome;
    if (outcome != .in_transaction) return outcome;
    for (index + 1..link.submitted) |later| switch (link.scenario.requests[later].kind) {
        .commit => return link.results[later].outcome,
        .rollback => return .not_committed,
        .rollback_to => if (goes_back_over(link, later, index)) return .not_committed,
        .statements, .script, .probe => {},
    };
    return .not_committed;
}

/// Whether the savepoint that the request at `back` names came before the one at `index`, or with it.
fn goes_back_over(link: *const Link, back: usize, index: usize) bool {
    const requests = link.scenario.requests;
    var set: usize = 0;
    for (requests[0..back], 0..) |*request, at| {
        for (request.savepoints) |sql| if (std.mem.indexOf(u8, requests[back].script, sql) != null) {
            set = at;
        };
    }
    return set <= index;
}

/// How many of the statements of a request write, or how many of those changes are in the database. A scenario writes with
/// each statement once, but for those that wait for a standby.
fn sum(link: *const Link, index: usize, is_in_database: bool) u32 {
    const request = &link.scenario.requests[index];
    var total: u32 = 0;
    for (request.parts) |*part| {
        total += count(link, switch (part.statement) {
            .declared => |statement| fixtures.statements[statement].sql,
            .dynamic => |dynamic| dynamic.sql,
            .copy => |copy| copy.sql,
        }, is_in_database);
    }
    var pieces = std.mem.tokenizeScalar(u8, request.script, ';');
    for (0..request.script.len) |_| {
        const piece = pieces.next() orelse break;
        total += count(link, std.mem.trim(u8, piece, " "), is_in_database);
    }
    return total;
}

fn count(link: *const Link, sql: []const u8, is_in_database: bool) u32 {
    const answer = sim.script.find(&fixtures.answers, sql) orelse return 0;
    return if (is_in_database) link.database.committed[answer] else @intFromBool(fixtures.answers[answer].writes);
}
