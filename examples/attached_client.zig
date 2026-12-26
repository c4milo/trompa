//! One query on a loop that other libraries use too. rotor's reactor gives each library a view of itself, such as an HTTP
//! server, a resolver and this client. Each one takes its own events, so the program gives no event to its owner. Here
//! the other part is a timer of the program.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const common = @import("common.zig");

const UsersSince = trompa.Statement(
    "SELECT id, email, last_seen FROM users WHERE created_at >= $1 ORDER BY created_at LIMIT 20",
    struct { since: trompa.Timestamp },
    struct { id: trompa.Uuid, email: []const u8, last_seen: ?trompa.Timestamp },
);

const Client = trompa_rotor.Client(.{ .statements = &.{UsersSince}, .connections = 1, .requests = 4, .reactor = .attached });
const Reactor = rotor.Reactor(rotor.Loop);

const seconds_per_day = 86_400;
const beat_ns = 10 * std.time.ns_per_ms;
/// The time that the client gets beside other work that waits, in shares.
const client_shares = 100;

/// Room for the client, and for the timer.
const reactor_options: Reactor.Options = .{ .loop = .{ .operations = Client.loop_operations + 1 } };
/// The alignment is on the variable, because Zig 0.16 can drop that of a field.
var reactor_memory: [Reactor.memory_bytes(&reactor_options)]u8 align(rotor.memory_alignment) = undefined;

/// Zig 0.16 needs the alignment here too: without it, its own backend can place the variable wrongly.
var program: Program align(@alignOf(Program)) = undefined;

const Program = struct {
    reactor: Reactor,
    settings: common.Settings,
    client: Client,
    /// The client makes it run when an event can be there.
    events: rotor.Task,
    /// The timer, which stands for another library.
    beat: rotor.Completion,
    beats: usize,
    has_answer: bool,

    fn on_events(self: *Program) void {
        while (self.client.take()) |event| switch (event.kind) {
            // `row.email` points into the client's memory, and is valid until the next `take`.
            .rows => |rows| while (rows.next(UsersSince) catch null) |row| {
                std.debug.print("{f} {s}\n", .{ row.id, row.email });
            },
            .done => |done| {
                std.debug.print("{d} users\n", .{done.rows_affected});
                self.has_answer = true;
            },
            .failed => |failure| {
                std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
                self.has_answer = true;
            },
            // The other events are those of a COPY and of a channel.
            else => unreachable,
        };
    }

    fn start_beat(self: *Program) void {
        const timer: rotor.Operation = .timer(0, beat_ns, 0);
        std.debug.assert(self.reactor.submit(&.{rotor.Completion.mark(&self.beat, timer)}, &.{}) == 1);
    }

    fn on_beat(self: *Program, _: rotor.Event) void {
        self.beats += 1;
        if (!self.has_answer) self.start_beat();
    }

    /// One round of the loop. Each part has a record on the reactor, so no event is left for the program.
    fn tick(self: *Program) !void {
        var events: [64]rotor.Event = undefined;
        if (try self.reactor.tick(&events, rotor.constants.wait_ns_max) != 0) return error.EventWithoutOwner;
    }
};

pub fn main(init: std.process.Init) !void {
    try common.require_backend(init);
    try program.reactor.init(&reactor_memory, &reactor_options);
    program.beat = .init(Program, "beat", Program.on_beat);
    program.beats = 0;
    program.has_answer = false;
    program.start_beat();
    // The first tick sets the clock of the reactor, which the client needs.
    try program.tick();

    program.events = .init(Program, "events", Program.on_events);
    try program.settings.read(init);
    try program.client.init(.{
        .io = init.io,
        .place = .{
            .loop = program.reactor.shared(),
            .group = try program.reactor.reserve_scheduling_group(client_shares),
            .task = &program.events,
        },
        .config = program.settings.config,
    });

    const now_seconds = std.Io.Clock.real.now(init.io).toSeconds();
    const since: trompa.Timestamp = try .from_unix_seconds(now_seconds - seconds_per_day);
    _ = try program.client.submit(UsersSince, .{ .since = since }, .{ .timeout = .fromSeconds(10) });
    while (!program.has_answer) try program.tick();

    // The reactor can run on for the other parts, so the client says when it has left.
    program.client.close();
    while (!program.client.closed()) try program.tick();
    std.debug.assert(program.beats > 0);
}
