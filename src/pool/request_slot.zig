//! The memory of one request or of one transaction, and the lists that hold them (docs/design.md §9).
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const core = @import("core");
const event = @import("event.zig");

/// The time of a deadline that never comes.
pub const never: u64 = std.math.maxInt(u64);

/// The place of a slot in the pool.
pub const Index = u16;
const index_bits: u6 = @bitSizeOf(Index);
const generation_one: u64 = 1 << index_bits;

/// What a request comes to when no connection says so. `order` is its place among all events of the pool.
pub const End = struct { cause: ?core.Cause, outcome: core.Outcome, order: u64 };

pub const RequestSlot = struct {
    /// The place of the slot, and its generation in the bits above. It is never zero, and no two uses share it.
    id: u64,
    phase: enum {
        free,
        /// It waits for a connection, or for the statements before it.
        queued,
        /// A connection has it.
        sent,
        /// A transaction that goes on. The program has not asked for its end.
        open,
        /// The program asked for the end of the transaction, and no connection has the request for it.
        ending,
        /// The program receives its channel.
        listening,
        /// It is the replication of the pool, with a session or without one.
        replicating,
        /// Its final event is on its way to the program.
        ended,
    } = .free,
    token: u64 = 0,
    deadline_ns: u64 = never,
    flow: event.Flow = .automatic,
    /// The server that the request or the transaction is for. It says which queue holds the slot.
    server: event.ServerRole = .primary,
    /// What a replica must have before it answers. Null once that is known, and for the primary.
    after: ?core.Position = null,
    wants_position: bool = false,
    request: connection.Request = undefined,
    parts: [connection.limits.batch_statements_max]connection.Part = undefined,
    /// The parameters, the text of SQL that is known only at run time, or the BEGIN of a transaction.
    memory: []align(@alignOf(u32)) u8,
    /// The neighbors in the one list that holds the slot.
    previous: ?Index = null,
    next: ?Index = null,
    connection: ?u8 = null,
    /// The transaction in whose list the statement waits, or the end of a transaction inside it.
    waits_in: ?Index = null,
    /// The transaction whose statement it is. `waits_in` is the outer one, which can have others inside.
    level: Index = undefined,
    /// Why the pool ends the request before its time.
    stop: ?core.Cause = null,
    /// The kind of server whose connections it lacked when the pool stopped it. Null when it had a connection.
    lacked_server: ?event.ServerRole = null,
    /// Whether rows came after that. The program does not get them, so the request cannot end well.
    has_lost_rows: bool = false,
    end: End = undefined,
    transaction: Transaction = .{},
    /// What a slot holds that listens to a channel.
    channel: ?Channel = null,
    span: event.Span = .{},

    /// The two commands hold the name in quotes.
    pub const Channel = struct { name: []const u8, listen: []const u8, unlisten: []const u8 };

    /// What a slot holds that is a transaction.
    pub const Transaction = struct {
        begin: []const u8 = "",
        is_read_only: bool = false,
        /// The transaction around this one, and how many there are. An outer one has none.
        parent: ?Index = null,
        depth: u8 = 0,
        /// The transaction inside this one that the program has not ended.
        child: ?Index = null,
        /// Whether the program asked to keep what a transaction inside another one did.
        is_kept: bool = false,
        /// The statements that no connection has.
        waiting: List = .{},
        is_queued: bool = false,
        /// Whether a connection has the BEGIN, or the SAVEPOINT.
        is_begun: bool = false,
        /// Whether a statement failed or never ran, so that the others may not commit.
        is_spoiled: bool = false,
        /// Why the transaction is over before the program ends it.
        loss: ?core.Cause = null,
        /// Whether nobody waits for its end.
        is_silent: bool = false,
    };

    pub fn init(index: usize, memory: []align(@alignOf(u32)) u8) RequestSlot {
        return .{ .id = generation_one | @as(Index, @intCast(index)), .memory = memory };
    }

    pub fn index_of(id: u64) Index {
        return @truncate(id);
    }

    /// Whether the slot is a transaction inside another one.
    pub fn is_nested(self: *const RequestSlot) bool {
        return self.transaction.parent != null;
    }

    /// Makes the slot ready for its next use. No handle of an earlier use names it.
    pub fn reset(self: *RequestSlot) void {
        self.* = .{ .id = self.id +% generation_one, .memory = self.memory };
        assert(self.id >> index_bits != 0);
    }

    /// The primary answers. It has each change.
    pub fn use_primary(self: *RequestSlot) void {
        self.server = .primary;
        self.after = null;
    }

    pub fn is_transaction(self: *const RequestSlot) bool {
        return self.phase == .open or self.phase == .ending;
    }

    /// Whether it waits for a connection of its own.
    pub fn is_in_queue(self: *const RequestSlot) bool {
        return self.transaction.is_queued or (self.phase == .queued and self.waits_in == null);
    }
};

/// Slots in the order in which they came. A slot is in one list at most.
pub const List = struct {
    first: ?Index = null,
    last: ?Index = null,

    pub fn push(self: *List, slots: []RequestSlot, index: Index) void {
        const slot = &slots[index];
        assert(slot.previous == null and slot.next == null and self.first != index);
        slot.previous = self.last;
        if (self.last) |last| slots[last].next = index else self.first = index;
        self.last = index;
    }

    /// Puts the slot before all others.
    pub fn push_first(self: *List, slots: []RequestSlot, index: Index) void {
        const slot = &slots[index];
        assert(slot.previous == null and slot.next == null and self.first != index);
        slot.next = self.first;
        if (self.first) |first| slots[first].previous = index else self.last = index;
        self.first = index;
    }

    pub fn remove(self: *List, slots: []RequestSlot, index: Index) void {
        const slot = &slots[index];
        assert(slot.previous != null or self.first == index);
        assert(slot.next != null or self.last == index);
        if (slot.previous) |previous| slots[previous].next = slot.next else self.first = slot.next;
        if (slot.next) |next| slots[next].previous = slot.previous else self.last = slot.previous;
        slot.previous = null;
        slot.next = null;
    }

    pub fn pop(self: *List, slots: []RequestSlot) ?Index {
        const index = self.first orelse return null;
        self.remove(slots, index);
        return index;
    }

    pub fn is_empty(self: *const List) bool {
        return self.first == null;
    }
};

// Tests.

const testing = std.testing;
const tested_slots: usize = 4;

fn expect_list(slots: []RequestSlot, list: *const List, expected: []const Index) !void {
    var found = list.first;
    var previous: ?Index = null;
    for (expected) |index| {
        try testing.expectEqual(index, found);
        try testing.expectEqual(previous, slots[index].previous);
        previous = index;
        found = slots[index].next;
    }
    try testing.expectEqual(null, found);
    try testing.expectEqual(previous, list.last);
}

test "a list keeps its order when a slot leaves it at any place" {
    for (0..tested_slots) |left| {
        var slots: [tested_slots]RequestSlot = undefined;
        for (&slots, 0..) |*slot, index| slot.* = .init(index, &.{});
        var list: List = .{};
        for (0..tested_slots) |index| list.push(&slots, @intCast(index));
        try expect_list(&slots, &list, &.{ 0, 1, 2, 3 });
        list.remove(&slots, @intCast(left));
        const rest: [tested_slots - 1]Index = switch (left) {
            0 => .{ 1, 2, 3 },
            1 => .{ 0, 2, 3 },
            2 => .{ 0, 1, 3 },
            else => .{ 0, 1, 2 },
        };
        try expect_list(&slots, &list, &rest);
        list.push(&slots, @intCast(left));
        for (rest) |index| try testing.expectEqual(index, list.pop(&slots));
        try testing.expectEqual(@as(Index, @intCast(left)), list.pop(&slots));
        try testing.expect(list.is_empty() and list.pop(&slots) == null);
        for (0..tested_slots) |index| list.push_first(&slots, @intCast(index));
        try expect_list(&slots, &list, &.{ 3, 2, 1, 0 });
    }
}

test "each use of a slot has an id of its own" {
    var slot: RequestSlot = .init(3, &.{});
    const first = slot.id;
    slot.reset();
    try testing.expect(slot.id != first and first != 0);
    try testing.expectEqual(3, RequestSlot.index_of(first));
    try testing.expectEqual(3, RequestSlot.index_of(slot.id));
}
