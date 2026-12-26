//! The driver on a loop that other parts of the program share (docs/design.md §4). rotor's reactor gives each library a
//! view of itself, `rotor.SharedLoop`. A driver of the kind `.attached` runs on that view, and none of its events comes to
//! the program's `tick`.
//!
//! On the reactor it has a record for each operation, which rotor calls with the operation's event. The event waits here,
//! so a tick's own work stays short. The driver then schedules the task of its owner, which calls `Driver.run`. The task
//! runs in a scheduling group, so the shares of the group say how much time it has beside the other work.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const trompa = @import("trompa");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

/// The kinds of the operations of one connection.
const kinds_count: u32 = std.enums.values(@FieldType(trompa.OperationId, "kind")).len;

/// How a driver gets its events. `.hosted`: the program runs a `rotor.Loop` and gives each event to `apply`, or the client
/// runs that loop in `wait`. `.attached`: a rotor reactor of the program gives them to the driver.
pub const Kind = enum { hosted, attached };

pub fn Loop(comptime kind: Kind) type {
    return if (kind == .hosted) rotor.Loop else rotor.SharedLoop;
}

/// What `init` takes for a loop.
pub fn InitLoop(comptime kind: Kind) type {
    return if (kind == .hosted) *rotor.Loop else AttachedOptions;
}

/// What a driver takes to join a reactor.
pub const AttachedOptions = struct {
    /// What `Reactor.shared()` gives. The reactor has ticked once.
    loop: *rotor.SharedLoop,
    /// The scheduling group that the work and `task` run in.
    group: rotor.SchedulingGroup,
    /// A task of the program. For a client, it runs when an event is there, and calls `take` until that gives null.
    /// For a driver alone, it calls `run`. It does not move until the client has `closed`.
    task: *rotor.Task,
};

/// What the start of a driver of this kind can fail with. A `.hosted` driver has no such failure.
pub fn StartError(comptime kind: Kind) type {
    return if (kind == .hosted) error{} else rotor.Reactor(rotor.Loop).AddPollerError || error{
        /// The clock of a reactor is 0 until its first tick, and the client needs the clock.
        ReactorHasNotTicked,
    };
}

/// What a start gives. Only a reactor can refuse one.
pub fn Started(comptime kind: Kind) type {
    return if (kind == .hosted) void else StartError(kind)!void;
}

/// Refuses a call that a client or a driver of the other kind has.
pub fn require(comptime kind: Kind, comptime wanted: Kind, comptime call: []const u8) void {
    if (kind != wanted) @compileError("trompa: `" ++ call ++ "` is for the kind `." ++ @tagName(wanted) ++ "` alone");
}

/// What a driver with these sockets has beside its loop.
pub fn Part(comptime kind: Kind, comptime sockets: u32) type {
    return if (kind == .hosted) Hosted else Attached(sockets);
}

/// A `.hosted` driver needs nothing.
const Hosted = struct {
    pub fn mark(_: *Hosted, operation: rotor.Operation) rotor.Operation {
        return operation;
    }

    pub fn wake(_: *Hosted) void {}

    pub fn leave(_: *Hosted) void {}
};

fn Attached(comptime sockets: u32) type {
    return struct {
        const Self = @This();
        /// A connection has one operation of each kind at most, so each has a record of its own.
        const records_count: u32 = sockets * kinds_count;
        /// Each event that waits is the end of an operation, or it has a shared buffer.
        const waiting_max: u32 = records_count + limits.shared_buffers_max;

        options: AttachedOptions,
        /// Whether the driver is on the reactor: from `join` to `leave`.
        is_joined: bool,
        poller: *rotor.Poller,
        records: [records_count]Record(Self),
        /// The events that no run took yet. The oldest is at `first`.
        waiting: [waiting_max]rotor.Event,
        first: u32,
        count: u32,

        comptime {
            assert(limits.attached_events_per_run_max <= rotor.constants.task_charge_max);
        }

        /// `poller` says when the driver has work, if nothing ends before.
        pub fn join(self: *Self, options: AttachedOptions, poller: *rotor.Poller) StartError(.attached)!void {
            if (options.loop.now_ns() == 0) return error.ReactorHasNotTicked;
            self.options = options;
            self.poller = poller;
            self.first = 0;
            self.count = 0;
            for (&self.records) |*record| {
                record.* = .{ .completion = .init(Record(Self), "completion", Record(Self).on_event), .part = self, .user_data = 0 };
            }
            try options.loop.add_poller(poller);
            self.is_joined = true;
        }

        /// The reactor has nothing of the driver after this, but for the owner's task.
        pub fn leave(self: *Self) void {
            assert(self.count == 0);
            if (!self.is_joined) return;
            self.options.loop.remove_poller(self.poller);
            self.is_joined = false;
        }

        /// The operation under the record of its place.
        pub fn mark(self: *Self, operation: rotor.Operation) rotor.Operation {
            const record = &self.records[record_of(operation.user_data)];
            record.user_data = operation.user_data;
            return rotor.Completion.mark(&record.completion, operation);
        }

        /// Makes the owner's task run, unless it is in the queue already. A driver that left has no more work.
        pub fn wake(self: *Self) void {
            if (self.is_joined) schedule(&self.options, self.options.task);
        }

        /// The event that waited longest.
        pub fn take(self: *Self) ?rotor.Event {
            if (self.count == 0) return null;
            const event = self.waiting[self.first];
            self.first = (self.first + 1) % waiting_max;
            self.count -= 1;
            return event;
        }

        fn add(self: *Self, event: rotor.Event) void {
            // An event that ends nothing and has no buffer says nothing.
            if (!event.is_final() and !event.flags.buffer) return;
            assert(self.is_joined and self.count < waiting_max);
            self.waiting[(self.first + self.count) % waiting_max] = event;
            self.count += 1;
            self.wake();
        }
    };
}

/// What rotor calls with the event of one operation. rotor takes the whole `user_data` for itself, so the driver's is here.
fn Record(comptime AttachedPart: type) type {
    return struct {
        completion: rotor.Completion,
        part: *AttachedPart,
        user_data: u64,

        fn on_event(record: *@This(), event: rotor.Event) void {
            var own = event;
            own.user_data = record.user_data;
            record.part.add(own);
        }
    };
}

/// The place of an operation's record: its connection, then its kind.
fn record_of(user_data: u64) usize {
    const id: u32 = @truncate(user_data);
    const kind = id & std.math.maxInt(u8);
    assert(kind < kinds_count);
    return (id >> constants.connection_shift) * kinds_count + kind;
}

/// Puts a task in the group of `options`, unless it is in the queue already.
pub fn schedule(options: *const AttachedOptions, task: *rotor.Task) void {
    if (options.loop.is_scheduled(task)) return;
    // rotor's bound is 65,536 tasks for each group, and a client has two.
    options.loop.schedule_in(options.group, task) catch @panic("trompa: the scheduling group of an attached client has no place for its task");
}
