//! The connections of a pool, and which of them changed (docs/design.md §9, "What a turn looks at"). One answer changes one
//! connection, and a pool can have many. So `turn` and `take` look only at those that changed since they looked last.
//!
//! - `change` is the one way to a connection that the caller can change, and it marks the connection.
//! - `settle` ends that for one connection. It notes what the pool must know of it while nothing changes.
const std = @import("std");
const assert = std.debug.assert;
const connection_slot = @import("connection_slot.zig");
const limits = @import("limits.zig");
const ConnectionSet = @import("connection_set.zig").ConnectionSet;
const ConnectionSlot = connection_slot.ConnectionSlot;
const Stash = connection_slot.Stash;
const never = @import("request_slot.zig").never;

pub const Connections = struct {
    /// For this file alone. The others get one with `change`, or read them with `all`.
    internal: []ConnectionSlot,
    /// Those that `turn` must look at.
    changed: ConnectionSet = .{},
    /// Those that `take` must read. Another one has nothing new for the program.
    unread: ConnectionSet = .{},
    /// Those that hold an event for the program, in the order of the events.
    stashed: Queue = .{},

    // What each connection is, as `note` saw it last.
    /// It can take a request from the queue.
    available: ConnectionSet = .{},
    /// It can start again.
    free: ConnectionSet = .{},
    /// Its login has keys to derive.
    deriving: ConnectionSet = .{},
    /// It wants a cancel, or it carries one.
    in_cancel: ConnectionSet = .{},
    /// It can be in one of the last three. One that runs requests is in none of them.
    unsteady: ConnectionSet = .{},
    /// The next time at which each one has work. That of one that changed counts for nothing.
    due_ns: [limits.sockets_max]u64 = @splat(never),
    /// The first of those times.
    first_due_ns: u64 = never,

    pub fn init(slots: []ConnectionSlot) Connections {
        assert(slots.len <= limits.sockets_max);
        var self: Connections = .{ .internal = slots };
        self.change_all();
        return self;
    }

    pub fn all(self: *const Connections) []const ConnectionSlot {
        return self.internal;
    }

    pub fn get(self: *const Connections, index: usize) *const ConnectionSlot {
        return &self.internal[index];
    }

    /// The connection, for a caller that changes it now.
    pub fn change(self: *Connections, index: usize) *ConnectionSlot {
        self.changed.add(index);
        self.unread.add(index);
        return &self.internal[index];
    }

    /// Notes how a send ended. Most sends take all that the connection had, and then no one has to look at it.
    pub fn complete_send(self: *Connections, index: usize, count: ?usize) void {
        const slot = &self.internal[index];
        slot.complete_send(count);
        if (!slot.is_sent()) _ = self.change(index);
    }

    pub fn change_all(self: *Connections) void {
        for (0..self.internal.len) |index| _ = self.change(index);
    }

    /// Marks each one whose time has come.
    pub fn change_due(self: *Connections, now_ns: u64) void {
        if (now_ns < self.first_due_ns) return;
        for (0..self.internal.len) |index| {
            if (now_ns >= self.due_ns[index]) _ = self.change(index);
        }
    }

    fn set_due(self: *Connections, index: usize, due_ns: u64) void {
        const last_ns = self.due_ns[index];
        self.due_ns[index] = due_ns;
        if (due_ns <= self.first_due_ns) {
            self.first_due_ns = due_ns;
        } else if (last_ns == self.first_due_ns) {
            self.find_first_due();
        }
    }

    noinline fn find_first_due(self: *Connections) void {
        self.first_due_ns = never;
        for (self.due_ns[0..self.internal.len]) |due_ns| self.first_due_ns = @min(self.first_due_ns, due_ns);
    }

    /// Notes which of those that changed can start, derive, or have a part in a cancel.
    pub fn note_changed(self: *Connections) void {
        var changed = self.changed;
        while (changed.take_first()) |index| self.note(index, self.internal[index].is_steady());
    }

    fn note(self: *Connections, index: usize, is_steady: bool) void {
        if (!is_steady or self.unsteady.has(index)) self.note_unsteady(index, is_steady);
    }

    noinline fn note_unsteady(self: *Connections, index: usize, is_steady: bool) void {
        const slot = &self.internal[index];
        self.unsteady.set(index, !is_steady);
        self.free.set(index, slot.is_free());
        self.deriving.set(index, slot.is_deriving());
        self.in_cancel.set(index, slot.is_in_cancel());
    }

    /// Nothing of the connection waits for `turn` any more, until the next change or its next time.
    pub fn settle(self: *Connections, index: usize, idle_probe_ns: u64) void {
        const slot = &self.internal[index];
        const is_steady = slot.is_steady();
        self.note(index, is_steady);
        const is_available = is_steady and slot.is_available();
        self.available.set(index, is_available);
        const end_ns = slot.first_end_ns();
        self.set_due(index, if (is_available) @min(end_ns, slot.idle_since_ns +| idle_probe_ns, slot.retire_at_ns) else end_ns);
        self.changed.remove(index);
        // Most connections have nothing to read here: they wait for the server, or for a request.
        if (is_steady and slot.connection.is_quiet()) self.unread.remove(index);
    }

    /// Keeps an event until the program takes it.
    pub inline fn stash(self: *Connections, index: u8, event: Stash) void {
        const slot = self.change(index);
        assert(slot.stash == null);
        slot.stash = event;
        self.stashed.push(index);
    }

    /// Lets go of the event that the program took. Most connections have nothing to read behind the last event of a request.
    pub fn end_stash(self: *Connections, index: usize) *ConnectionSlot {
        const slot = &self.internal[index];
        assert(slot.stash != null);
        slot.stash = null;
        self.changed.add(index);
        if (!slot.connection.is_quiet()) self.unread.add(index);
        return slot;
    }

    /// Drops an event that the program did not take.
    pub fn drop_stash(self: *Connections, index: u8) void {
        self.change(index).stash = null;
        self.stashed.remove(index);
    }
};

/// Connections in the order in which they came. Each one is in it once at most.
const Queue = struct {
    places: [limits.sockets_max]u8 = undefined,
    start: usize = 0,
    count: usize = 0,

    fn push(self: *Queue, index: u8) void {
        assert(self.count < self.places.len);
        self.places[self.place_of(self.count)] = index;
        self.count += 1;
    }

    pub fn first(self: *const Queue) ?u8 {
        return if (self.count == 0) null else self.places[self.start];
    }

    pub fn pop(self: *Queue) void {
        assert(self.count > 0);
        self.start = self.place_of(1);
        self.count -= 1;
    }

    fn remove(self: *Queue, index: u8) void {
        var kept: usize = 0;
        for (0..self.count) |offset| {
            const other = self.places[self.place_of(offset)];
            if (other == index) continue;
            self.places[self.place_of(kept)] = other;
            kept += 1;
        }
        assert(kept + 1 == self.count);
        self.count = kept;
    }

    fn place_of(self: *const Queue, offset: usize) usize {
        const place = self.start + offset;
        return if (place < self.places.len) place else place - self.places.len;
    }
};

const testing = std.testing;

test "a connection that needs its cancel no more has no part in one" {
    var slots = [_]ConnectionSlot{.init(&.{}, &.{})};
    slots[0].phase = .open;
    slots[0].connection.phase = .ready;
    slots[0].cancel = .wanted;
    var connections: Connections = .init(&slots);
    connections.note_changed();
    try testing.expectEqual(0, connections.in_cancel.first());
    connections.change(0).cancel = .none;
    connections.note_changed();
    try testing.expectEqual(null, connections.in_cancel.first());
}

test "a queue keeps its order when a connection leaves it at any place, also at the end of its memory" {
    for ([_]u8{ 4, 5, 6 }, [_][2]u8{ .{ 5, 6 }, .{ 4, 6 }, .{ 4, 5 } }) |left, rest| {
        for (limits.sockets_max - 3..limits.sockets_max) |start| {
            var queue: Queue = .{ .start = start };
            for ([_]u8{ 4, 5, 6 }) |index| queue.push(index);
            queue.remove(left);
            for (rest) |index| {
                try testing.expectEqual(index, queue.first());
                queue.pop();
            }
            try testing.expectEqual(null, queue.first());
        }
    }
}

test "a connection that still has bytes to read is read again" {
    var input = "Z\x00\x00\x00\x05I".*;
    var slots = [_]ConnectionSlot{.init(&input, &.{})};
    slots[0].phase = .open;
    slots[0].connection = .init(&.{ .input = &input, .output = &.{}, .statements = &.{} });
    slots[0].connection.phase = .ready;
    var connections: Connections = .init(&slots);
    connections.settle(0, 0);
    try testing.expect(connections.unread.is_empty());
    _ = connections.change(0);
    slots[0].connection.input.end = input.len;
    connections.settle(0, 0);
    try testing.expectEqual(0, connections.unread.first());
}

test "the first time at which a connection has work is right after each change of one" {
    var slots: [3]ConnectionSlot = @splat(.init(&.{}, &.{}));
    var connections: Connections = .init(&slots);
    try testing.expectEqual(never, connections.first_due_ns);
    // The place, its new time, and the first time of all.
    for ([_][3]u64{ .{ 1, 50, 50 }, .{ 0, 70, 50 }, .{ 0, 40, 40 }, .{ 0, 70, 50 }, .{ 2, 50, 50 }, .{ 1, 60, 50 }, .{ 2, never, 60 }, .{ 1, 80, 70 }, .{ 0, never, 80 }, .{ 1, never, never } }) |change| {
        connections.set_due(@intCast(change[0]), change[1]);
        try testing.expectEqual(change[2], connections.first_due_ns);
    }
}

test "a connection whose event the program took is read again only when it has something to read" {
    var input = "Z\x00\x00\x00\x05I".*;
    var slots = [_]ConnectionSlot{.init(&input, &.{})};
    slots[0].phase = .open;
    slots[0].connection = .init(&.{ .input = &input, .output = &.{}, .statements = &.{} });
    slots[0].connection.phase = .ready;
    var connections: Connections = .init(&slots);
    for ([_]usize{ 0, input.len }) |bytes| {
        connections.settle(0, 0);
        slots[0].connection.input.end = bytes;
        connections.stash(0, .{ .request = 0, .is_final = true, .order = 0, .event = .{ .handle = undefined, .token = 0, .kind = .listening } });
        connections.unread = .{};
        connections.changed = .{};
        _ = connections.end_stash(0);
        try testing.expectEqual(bytes > 0, connections.unread.has(0));
        try testing.expect(connections.changed.has(0) and slots[0].stash == null);
    }
}
