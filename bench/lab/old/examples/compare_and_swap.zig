//! A transaction that happens once, however often it is tried. It moves a counter from the value
//! the caller expects to the next one, and records the request that asked for it.
//!
//! `advances` has the primary key `advances_pkey` on `request_id`. The insert goes first, so a
//! second try waits in the index for the first one to end. It then fails with `unique_violation`
//! when the first one committed. So `unknown` is safe to try again with the same `request_id`.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const Record = trompa.Statement(
    "INSERT INTO advances (request_id, counter_id) VALUES ($1, $2)",
    struct { request_id: trompa.Uuid, counter_id: trompa.Uuid },
    struct {},
);
const Advance = trompa.Statement(
    "UPDATE counters SET value = value + 1 WHERE id = $1 AND value = $2 RETURNING value",
    struct { id: trompa.Uuid, expected: i64 },
    struct { value: i64 },
);

const Client = trompa_rotor.Client(.{ .statements = &.{ Record, Advance }, .connections = 1, .requests = 4 });

const Answer = enum {
    advanced,
    /// An earlier try of this request committed.
    advanced_before,
    /// The counter does not hold the value that the caller expects.
    conflict,
    /// Nothing changed, and the same call can succeed now.
    try_again,
    /// The connection ended during the commit. The transaction may have happened.
    unknown,
    failed,
};

/// One try. The program gives it each event that carries its token.
const Attempt = struct {
    client: *Client,
    request_id: trompa.Uuid,
    counter_id: trompa.Uuid,
    expected: i64,
    transaction: trompa.Transaction = .none,
    record: trompa.Handle = .none,
    advance: trompa.Handle = .none,
    /// The commit or the rollback, which ends the try.
    end: trompa.Handle = .none,
    moved: bool = false,
    answer: Answer = .failed,

    /// The BEGIN, the insert and the update go in one write.
    fn start(attempt: *Attempt) trompa.SubmitError!void {
        attempt.transaction = try attempt.client.begin(.{ .timeout = try_timeout });
        errdefer attempt.client.abandon(attempt.transaction);
        attempt.record = try attempt.client.submit_in(attempt.transaction, Record, .{
            .request_id = attempt.request_id,
            .counter_id = attempt.counter_id,
        }, .{ .timeout = try_timeout });
        attempt.advance = try attempt.client.submit_in(attempt.transaction, Advance, .{
            .id = attempt.counter_id,
            .expected = attempt.expected,
        }, .{ .timeout = try_timeout });
    }

    /// Takes one event, and returns the answer with the last one.
    fn on_event(attempt: *Attempt, event: trompa.Event) !?Answer {
        if (event.handle == attempt.end) return attempt.on_end(event);
        switch (event.kind) {
            .rows => |rows| if (try rows.next(Advance)) |_| {
                attempt.moved = true;
            },
            .done => if (event.handle == attempt.advance) {
                attempt.answer = if (attempt.moved) .advanced else .conflict;
                try attempt.finish();
            },
            // The first failure names the cause. The update after a failed insert fails too.
            .failed => |failure| if (attempt.end == .none) {
                attempt.answer = answer_of(&failure);
                try attempt.finish();
            },
            // The other events are those of a COPY and of a channel.
            else => unreachable,
        }
        return null;
    }

    fn finish(attempt: *Attempt) !void {
        attempt.end = if (attempt.moved)
            try attempt.client.commit(attempt.transaction, .{ .timeout = try_timeout })
        else
            try attempt.client.rollback(attempt.transaction, .{ .timeout = try_timeout });
    }

    fn on_end(attempt: *const Attempt, event: trompa.Event) ?Answer {
        switch (event.kind) {
            .done => return attempt.answer,
            .failed => |failure| {
                // A rollback that fails changes nothing: a lost connection rolls back too.
                if (!attempt.moved) return attempt.answer;
                return if (failure.outcome == .unknown) .unknown else answer_of(&failure);
            },
            else => return null,
        }
    }

    fn answer_of(failure: *const trompa.Failure) Answer {
        // With no answer from the server, a transaction that was not committed left nothing.
        const server = failure.server orelse return .try_again;
        return switch (server.sqlstate) {
            .unique_violation => if (server.is_constraint("advances_pkey"))
                .advanced_before
            else
                .failed,
            .serialization_failure, .deadlock_detected => .try_again,
            else => .failed,
        };
    }
};

const tries_max = 5;
const try_timeout: std.Io.Duration = .fromSeconds(5);

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

/// Moves the counter of the nil UUID from 0 to 1.
pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });

    // The caller chooses the id of its request, and gives the same one when it asks again.
    var request_id: trompa.Uuid = undefined;
    init.io.random(&request_id.bytes);
    for (0..tries_max) |_| {
        const answer = try run_attempt(request_id);
        std.debug.print("{t}\n", .{answer});
        if (answer != .try_again and answer != .unknown) break;
    }
    try client.finish();
}

fn run_attempt(request_id: trompa.Uuid) !Answer {
    var attempt: Attempt = .{
        .client = &client,
        .request_id = request_id,
        .counter_id = .{ .bytes = @splat(0) },
        .expected = 0,
    };
    try attempt.start();
    while (try client.wait()) |event| {
        if (try attempt.on_event(event)) |answer| return answer;
    }
    return error.NoAnswer;
}
