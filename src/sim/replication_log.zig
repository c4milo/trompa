//! The log of a simulated database, and the slot whose client gets its changes (docs/design.md §13). It outlives each
//! session, and a crash of the server does not change it.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const limits = @import("limits.zig");

/// A table as its server describes it.
pub const LogTable = struct {
    id: u32,
    schema: []const u8 = "public",
    name: []const u8,
    /// The replica identity: `d` for the primary key, `f` for the whole row, `n` for none.
    identity: u8 = 'd',
    columns: []const LogColumn,
};

pub const LogColumn = struct { name: []const u8, type_id: u32, is_key: bool = false };

pub const LogValue = union(enum) {
    null,
    /// A long value that the change left as it was.
    unchanged,
    text: []const u8,
    binary: []const u8,
};

pub const LogChange = struct {
    kind: enum { insert, update, delete, truncate },
    /// One table, or those of a truncate.
    tables: []const *const LogTable,
    /// What the server sends of the row before the change: the key alone, or the whole row, as the table says.
    old: ?[]const LogValue = null,
    new: []const LogValue = &.{},
};

/// A transaction that committed. The texts and the values are of the test.
pub const Transaction = struct {
    id: u32,
    changes: []const LogChange,
    /// Where its commit is, and the place behind it.
    commit: u64,
    end: u64,
};

pub const Slot = struct {
    name: []const u8,
    confirmed: u64,
    is_lost: bool = false,
    /// The process that uses it. No other session can use it then.
    owner: ?u32 = null,
    /// The clock of the client in its last status: microseconds since 2000.
    status_at_us: ?i64 = null,
};

pub const Log = struct {
    system: u64 = 7_521_034_417_822_934_120,
    timeline: u32 = 1,
    /// The place behind the last record.
    end: u64 = 1,
    transactions: [limits.transactions_max]Transaction = undefined,
    transaction_count: usize = 0,
    slot: ?Slot = null,
    /// The name of a slot that a client made.
    slot_name: [limits.slot_name_bytes_max]u8 = undefined,
    /// The error of the server when it writes the file of a new slot.
    slot_file_error: ?*const [constants.state_code_bytes]u8 = null,
    /// When the transactions end that a new slot waits for.
    slot_ready_ns: u64 = 0,
    publication: ?[]const u8 = null,
    /// The publication is not there for the changes before this place.
    published_from: u64 = 0,
    /// Whether the server gives a warning for such a change and passes over it, as PostgreSQL 18 does. An older one gives
    /// an error.
    passes_over: bool = true,
    /// `max_slot_wal_keep_size`, where -1 says that there is no limit.
    limit_megabytes: i64 = 64,
    may_replicate: bool = true,
    /// The file of the history of the timelines.
    history: [limits.history_bytes_max]u8 = undefined,
    history_len: usize = 0,

    /// A transaction commits.
    pub fn commit(self: *Log, changes: []const LogChange) void {
        const at = self.end + changes.len + 1;
        self.transactions[self.transaction_count] = .{ .id = @intCast(self.transaction_count + 1), .changes = changes, .commit = at, .end = at + 1 };
        self.transaction_count += 1;
        self.end = at + 1;
    }

    /// A client makes the slot, at the end of the log.
    pub fn make_slot(self: *Log, name: []const u8) void {
        assert(self.slot == null);
        @memcpy(self.slot_name[0..name.len], name);
        self.slot = .{ .name = self.slot_name[0..name.len], .confirmed = self.end };
    }

    /// Another database of the server writes, so no client of the slot gets anything.
    pub fn grow(self: *Log, count: u64) void {
        self.end += count;
    }

    /// The primary is gone, and a standby that has the log before `at` takes its place. Its slot was at `slot_at`.
    pub fn fail_over(self: *Log, at: u64, slot_at: u64) void {
        assert(at <= self.end and slot_at <= at);
        const line = std.fmt.bufPrint(self.history[self.history_len..], "{d}\t0/{X}\tno recovery target specified\n", .{ self.timeline, at }) catch unreachable;
        self.history_len += line.len;
        self.timeline += 1;
        self.end = at;
        for (0..self.transaction_count) |_| {
            if (self.transactions[self.transaction_count - 1].end <= at) break;
            self.transaction_count -= 1;
        }
        if (self.slot) |*slot| slot.* = .{ .name = slot.name, .confirmed = @min(slot.confirmed, slot_at), .is_lost = slot.is_lost };
    }

    /// The first transaction whose commit is not before `start`.
    pub fn first_after(self: *const Log, start: u64) usize {
        for (self.transactions[0..self.transaction_count], 0..) |*transaction, index| {
            if (transaction.commit >= start) return index;
        }
        return self.transaction_count;
    }
};

const testing = std.testing;

test "a standby that takes over lacks what it did not have" {
    var log: Log = .{ .slot = .{ .name = "s", .confirmed = 9, .owner = 3 } };
    log.commit(&.{});
    log.commit(&.{});
    const first_end = log.transactions[0].end;
    log.slot.?.confirmed = log.end;
    log.fail_over(first_end, 1);
    try testing.expectEqual(1, log.transaction_count);
    try testing.expect(log.timeline == 2 and log.end == first_end and log.slot.?.confirmed == 1 and log.slot.?.owner == null);
    log.fail_over(first_end, 1);
    try testing.expectEqualStrings("1\t0/3\tno recovery target specified\n2\t0/3\tno recovery target specified\n", log.history[0..log.history_len]);
}

test "a client goes on from the first commit that it does not have" {
    var log: Log = .{};
    for (0..3) |_| log.commit(&.{});
    try testing.expectEqual(0, log.first_after(0));
    try testing.expectEqual(1, log.first_after(log.transactions[0].end));
    try testing.expectEqual(3, log.first_after(log.end));
}
