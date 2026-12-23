//! A transaction that happens once, however often it is tried. It moves a counter from the value
//! the caller expects to the next one, and records the request that asked for it.
//!
//! `advances` has the primary key `advances_pkey` on `request_id`. The insert goes first, so a
//! second try waits in the index for the first one to end. It then fails with `unique_violation`
//! when the first one committed. So `unknown` is safe to try again with the same `request_id`.
const std = @import("std");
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

const Pool = trompa.Pool(.{ .statements = &.{ Record, Advance }, .connections = 1, .requests = 4 });
const Driver = trompa_rotor.Driver(Pool, .{});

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
    pool: *Pool,
    request_id: trompa.Uuid,
    counter_id: trompa.Uuid,
    expected: i64,
    options: trompa.RequestOptions,
    transaction: trompa.Transaction = .none,
    record: trompa.Handle = .none,
    advance: trompa.Handle = .none,
    /// The commit or the rollback, which ends the try.
    end: trompa.Handle = .none,
    moved: bool = false,
    answer: Answer = .failed,

    /// The BEGIN, the insert and the update go in one write.
    fn start(attempt: *Attempt, now_ns: u64) trompa.SubmitError!void {
        const deadline_ns = attempt.options.deadline_ns;
        attempt.transaction = try attempt.pool.begin(&.{ .deadline_ns = deadline_ns }, now_ns);
        errdefer attempt.pool.abandon(attempt.transaction, now_ns);
        attempt.record = try attempt.pool.submit_in(attempt.transaction, Record, .{
            .request_id = attempt.request_id,
            .counter_id = attempt.counter_id,
        }, &attempt.options, now_ns);
        attempt.advance = try attempt.pool.submit_in(attempt.transaction, Advance, .{
            .id = attempt.counter_id,
            .expected = attempt.expected,
        }, &attempt.options, now_ns);
    }

    /// Takes one event, and returns the answer with the last one.
    fn on_event(attempt: *Attempt, event: trompa.Event, now_ns: u64) !?Answer {
        if (event.handle == attempt.end) return attempt.on_end(event);
        switch (event.kind) {
            .rows => |rows| if (try rows.next(Advance)) |_| {
                attempt.moved = true;
            },
            .done => if (event.handle == attempt.advance) {
                attempt.answer = if (attempt.moved) .advanced else .conflict;
                try attempt.finish(now_ns);
            },
            // The first failure names the cause. The update after a failed insert fails too.
            .failed => |failure| if (attempt.end == .none) {
                attempt.answer = answer_of(&failure);
                try attempt.finish(now_ns);
            },
        }
        return null;
    }

    fn finish(attempt: *Attempt, now_ns: u64) trompa.SubmitError!void {
        attempt.end = if (attempt.moved)
            try attempt.pool.commit(attempt.transaction, &attempt.options, now_ns)
        else
            try attempt.pool.rollback(attempt.transaction, &attempt.options, now_ns);
    }

    fn on_end(attempt: *const Attempt, event: trompa.Event) ?Answer {
        switch (event.kind) {
            .rows => return null,
            .done => return attempt.answer,
            .failed => |failure| {
                // A rollback that fails changes nothing: a lost connection rolls back too.
                if (!attempt.moved) return attempt.answer;
                return if (failure.outcome == .unknown) .unknown else answer_of(&failure);
            },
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
const try_limit_ns = 5 * std.time.ns_per_s;

var host: common.Host = undefined;
var settings: common.Settings = undefined;
var pool: Pool = undefined;
var driver: Driver = undefined;

/// Moves the counter of the nil UUID from 0 to 1.
pub fn main(init: std.process.Init) !void {
    try host.init(init);
    try settings.read(init);
    try pool.init(&settings.config, host.crypto);
    try driver.init(&pool, &host.loop);

    // The caller chooses the id of its request, and gives the same one when it asks again.
    var request_id: trompa.Uuid = undefined;
    host.crypto.random.bytes(&request_id.bytes);
    for (0..tries_max) |_| {
        const answer = try run_attempt(request_id);
        std.debug.print("{t}\n", .{answer});
        if (answer != .try_again and answer != .unknown) break;
    }
    pool.close(host.now().monotonic_ns);
    while (!pool.closed()) try host.tick(&driver);
}

fn run_attempt(request_id: trompa.Uuid) !Answer {
    const start_ns = host.now().monotonic_ns;
    var attempt: Attempt = .{
        .pool = &pool,
        .request_id = request_id,
        .counter_id = .{ .bytes = @splat(0) },
        .expected = 0,
        .options = .{ .deadline_ns = start_ns + try_limit_ns },
    };
    try attempt.start(start_ns);
    while (true) {
        try host.tick(&driver);
        while (pool.take()) |event| {
            if (try attempt.on_event(event, host.now().monotonic_ns)) |answer| return answer;
        }
    }
}
