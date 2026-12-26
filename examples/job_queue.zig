//! A queue of jobs in a table. The program that adds a job also sends a NOTIFY, so a worker starts it at once, and no
//! worker asks the server again and again.
//!
//! The table is `CREATE TABLE jobs (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, task text NOT NULL)`. A job
//! leaves the table when a worker takes it, so a job is done once at most: one whose worker stops half way is lost.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const AddJob = trompa.Statement("INSERT INTO jobs (task) VALUES ($1)", struct { task: []const u8 }, struct {});
/// Two workers never get the same job, and none waits for the other.
const TakeJob = trompa.Statement(
    "DELETE FROM jobs WHERE id = (SELECT id FROM jobs ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING task",
    struct {},
    struct { task: []const u8 },
);

/// `listener` gives the client one connection more, which receives the notifications.
const Client = trompa_rotor.Client(.{ .statements = &.{ AddJob, TakeJob, trompa.Notify }, .connections = 2, .requests = 8, .listener = true });

const tasks = [_][]const u8{ "send the welcome mail", "resize the photo" };

var loop: rotor.Loop = undefined;
var settings: common.Settings = undefined;
var client: Client = undefined;

pub fn main(init: std.process.Init) !void {
    try common.start_loop(&loop, init);
    try settings.read(init);
    try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
    for (tasks) |task| try add(task);
    try work(tasks.len);
    try client.finish();
}

/// The row and the NOTIFY commit together. So a worker that learns of the job finds it.
fn add(task: []const u8) !void {
    _ = try client.submit_batch(.{ .{ AddJob, .{ .task = task } }, .{ trompa.Notify, .{ .channel = "jobs" } } }, .{});
}

/// Does this many jobs. A real worker has no end.
fn work(jobs: usize) !void {
    var worker: Worker = .{};
    _ = try client.listen("jobs", .{});
    while (worker.jobs_done < jobs) {
        const event = try client.wait() orelse unreachable;
        switch (event.kind) {
            // `listening` comes at the start and after each reconnect. The jobs that came before it have no notification.
            .listening, .notification => worker.can_have_job = true,
            .failed => |failure| return report(&failure),
            // The answer to a NOTIFY has a row too.
            else => if (event.handle == worker.taking) try worker.on_answer(&event),
        }
        try worker.take_job();
    }
}

const Worker = struct {
    jobs_done: usize = 0,
    /// Whether the table can have a job.
    can_have_job: bool = false,
    /// The request that takes a job from the table.
    taking: trompa.Handle = .none,

    fn take_job(self: *Worker) !void {
        if (!self.can_have_job or self.taking != .none) return;
        self.can_have_job = false;
        self.taking = try client.submit(TakeJob, .{}, .{});
    }

    fn on_answer(self: *Worker, event: *const trompa.Event) !void {
        switch (event.kind) {
            .rows => |rows| while (try rows.next(TakeJob)) |job| {
                std.debug.print("{s}\n", .{job.task});
                self.jobs_done += 1;
            },
            .done => |done| {
                self.taking = .none;
                // There can be one more behind this one.
                if (done.rows_affected > 0) self.can_have_job = true;
            },
            else => unreachable,
        }
    }
};

fn report(failure: *const trompa.Failure) error{Failed} {
    std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
    if (failure.server) |server| std.debug.print("{s}\n", .{server.message});
    return error.Failed;
}
