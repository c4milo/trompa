//! What a random program asked of a pool, what it was told, and what must be true of both (docs/design.md §4, §7
//! and §8).
const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const log_check = @import("log_check.zig");
const Handle = pool_module.Handle;
const never: u64 = std.math.maxInt(u64);

pub const Final = struct { cause: ?core.Cause, outcome: core.Outcome, at_ns: u64 };

/// One call that has a final event.
pub const Request = struct {
    handle: Handle,
    /// The place of its transaction, for a statement or an end of one.
    transaction: ?usize = null,
    is_end: bool = false,
    writes: [limits.request_writes_max]usize = undefined,
    writes_count: usize = 0,
    /// The results with rows that it asked for, and the rows that came.
    selects: usize = 0,
    rows: usize = 0,
    is_slow_select: bool = false,
    /// Whether it asks how much of the log the server sees, which must be `after` at least, and what came.
    asks_place: bool = false,
    after: ?pool_module.Position = null,
    place: ?u64 = null,
    wants_position: bool = false,
    /// A COPY from the client: which one, what the program gave, and whether it said that this was all.
    copy: ?usize = null,
    given: usize = 0,
    is_finished: bool = false,
    /// A channel that the program listens to, and how many notices of the database its program knows of. It reads its
    /// tables after each event, so it knows of those that came before.
    channel: ?usize = null,
    known: usize = 0,
    /// The place after its last notice.
    next_notice: usize = 0,
    is_manual: bool = false,
    submitted_at_ns: u64,
    /// The first of its deadline and of the time when the program canceled it.
    stops_at_ns: u64,
    final: ?Final = null,

    pub fn add_write(self: *Request, write: usize) void {
        self.writes[self.writes_count] = write;
        self.writes_count += 1;
    }

    fn has_standby(self: *const Request) bool {
        for (self.writes[0..self.writes_count]) |write| {
            if (fixtures.Write.of(write) == .standby) return true;
        }
        return false;
    }
};

pub const Transaction = struct {
    id: pool_module.Transaction,
    /// The place of the one around it, or null for one that is inside none.
    parent: ?usize = null,
    state: enum { open, committing, rolled_back } = .open,
    /// Its deadline, until the program ends it. The end has one of its own.
    stops_at_ns: u64,
    after: ?pool_module.Position = null,
};

pub const Ledger = struct {
    requests: [limits.program_requests_max]Request = undefined,
    requests_count: usize = 0,
    transactions: [limits.program_transactions_max]Transaction = undefined,
    transactions_count: usize = 0,
    write_owners: [fixtures.changes_count]?usize = @splat(null),
    /// The last place in the log that the program learned of.
    position: ?pool_module.Position = null,
    /// Changes with each event, so two runs of one seed can be compared.
    trace: u64 = 0,

    pub fn all_requests(self: *Ledger) []Request {
        return self.requests[0..self.requests_count];
    }

    pub fn all_transactions(self: *Ledger) []Transaction {
        return self.transactions[0..self.transactions_count];
    }

    /// Whether the program can start `count` more requests.
    pub fn has_space(self: *const Ledger) bool {
        return self.requests_count < self.requests.len;
    }

    /// Notes a request that the pool took.
    pub fn add(self: *Ledger, request: *const Request) void {
        const index = self.requests_count;
        self.requests[index] = request.*;
        self.requests_count += 1;
        for (request.writes[0..request.writes_count]) |write| {
            assert(self.write_owners[write] == null);
            self.write_owners[write] = index;
        }
    }

    pub fn add_transaction(self: *Ledger, transaction: *const Transaction) void {
        self.transactions[self.transactions_count] = transaction.*;
        self.transactions_count += 1;
    }

    pub fn depth_of(self: *const Ledger, transaction: usize) usize {
        var depth: usize = 0;
        var found = transaction;
        while (depth < self.transactions_count) : (depth += 1) found = self.transactions[found].parent orelse break;
        return depth;
    }

    /// The transaction inside this one that takes statements.
    pub fn innermost_of(self: *const Ledger, transaction: usize) usize {
        var found = transaction;
        // Each one is behind the one around it.
        for (transaction + 1..self.transactions_count) |index| {
            if (self.transactions[index].parent == found and self.transactions[index].state == .open) found = index;
        }
        return found;
    }

    /// A transaction that the program has not ended, and a request of it that failed.
    pub fn failed_open(self: *const Ledger) ?usize {
        for (self.requests[0..self.requests_count]) |*request| {
            const final = request.final orelse continue;
            const transaction = request.transaction orelse continue;
            if (final.cause != null and self.transactions[transaction].state == .open) return transaction;
        }
        return null;
    }

    /// The program ended a transaction, so those inside it that were open ended too.
    pub fn drop_open(self: *Ledger, transaction: usize) void {
        for (transaction + 1..self.transactions_count) |index| {
            if (self.transactions[index].state == .open and self.is_inside(index, transaction)) self.transactions[index].state = .rolled_back;
        }
    }

    /// Whether the transaction is `around`, or inside it.
    fn is_inside(self: *const Ledger, transaction: ?usize, around: usize) bool {
        var found = transaction;
        for (0..self.transactions_count) |_| {
            const index = found orelse return false;
            if (index == around) return true;
            found = self.transactions[index].parent;
        }
        return false;
    }

    /// The request of an event.
    pub fn find(self: *Ledger, handle: Handle) !*Request {
        for (self.all_requests()) |*request| {
            if (request.handle == handle and request.final == null) return request;
        }
        return error.UnknownHandle;
    }

    /// The request that listens to the channel.
    pub fn listener_of(self: *Ledger, channel: usize) ?*Request {
        for (self.all_requests()) |*request| {
            if (request.channel == channel and request.final == null) return request;
        }
        return null;
    }

    /// Whether each request has its final event, and each one that listens has missed nothing.
    pub fn is_settled(self: *Ledger, database: *const sim.Database) bool {
        for (self.all_requests()) |*request| {
            if (request.final != null) continue;
            const channel = request.channel orelse return false;
            for (database.notices[request.known..database.notice_count]) |*notice| {
                if (std.mem.eql(u8, notice.channel, fixtures.channels[channel])) return false;
            }
        }
        return true;
    }

    /// Notes that an event came now.
    pub fn note(self: *Ledger, event: *const pool_module.Event, now_ns: u64) void {
        self.trace = std.hash.int(self.trace ^ @intFromEnum(event.handle) ^ now_ns);
    }

    /// Takes an event of the pool. Its slices are still valid.
    pub fn take(self: *Ledger, event: *const pool_module.Event, database: *const sim.Database, now_ns: u64) !void {
        const request = try self.find(event.handle);
        try testing.expectEqual(token_of(request), event.token);
        try log_check.check_span(&event.kind, now_ns);
        self.note(event, now_ns);
        switch (event.kind) {
            .rows => |rows| {
                try testing.expect(request.stops_at_ns > now_ns);
                if (request.asks_place) return see_place(request, rows, database);
                request.rows += try count_rows(rows);
            },
            .copy_data => |reader| {
                try testing.expect(request.stops_at_ns > now_ns);
                for (0..limits.event_rows_max) |_| {
                    try testing.expectEqualStrings("1\n", reader.next() orelse break);
                    request.rows += 1;
                } else return error.TooManyRows;
            },
            // The program takes them before the ledger.
            .credential_wanted, .replicating, .slot_made, .change => unreachable,
            .listening => try know(request, database, now_ns),
            .notification => |notification| {
                const place = try fixtures.place_of(notification.payload);
                try testing.expectEqualDeep(database.notices[0..database.notice_count][place], sim.script.Notice{ .channel = notification.channel, .payload = notification.payload, .process_id = notification.process_id });
                try testing.expectEqualStrings(fixtures.channels[request.channel.?], notification.channel);
                try testing.expect(place >= request.next_notice);
                request.next_notice = place + 1;
                try know(request, database, now_ns);
            },
            // The program gives its data after this.
            .copy_writable => try testing.expect(request.stops_at_ns > now_ns and request.copy != null and !request.is_finished),
            .done => |*done| {
                request.final = .{ .cause = null, .outcome = done.outcome, .at_ns = now_ns };
                if (done.position) |position| try self.check_position(request, position, database);
                if (request.copy == null) return;
                try testing.expect(request.is_finished);
                try testing.expectEqual(request.given, done.rows_affected);
            },
            .failed => |*failed| {
                request.final = .{ .cause = failed.cause, .outcome = failed.outcome, .at_ns = now_ns };
                if (failed.server) |server| try testing.expect(server.message.len > 0);
            },
        }
    }

    /// A read sees each change that it asks for, whatever server has it.
    fn see_place(request: *Request, rows: *pool_module.Rows, database: *const sim.Database) !void {
        try testing.expectEqual(null, request.place);
        const place: u64 = @intCast((try rows.next(fixtures.SelectPlace)).?.place);
        try testing.expect(place <= database.position);
        if (request.after) |after| try testing.expect(place >= @intFromEnum(after));
        request.place = place;
    }

    /// The changes of a request are before the position that it comes with.
    fn check_position(self: *Ledger, request: *const Request, position: pool_module.Position, database: *const sim.Database) !void {
        const place = @intFromEnum(position);
        try testing.expect(request.wants_position and place <= database.position);
        for (self.all_requests()) |*other| {
            const is_same = if (request.is_end) self.is_inside(other.transaction, request.transaction.?) else other == request;
            if (!is_same) continue;
            for (other.writes[0..other.writes_count]) |write| try testing.expect(database.committed_at[write] <= place);
        }
        self.position = position;
    }

    fn know(request: *Request, database: *const sim.Database, now_ns: u64) !void {
        try testing.expect(request.channel != null and request.stops_at_ns > now_ns);
        request.known = database.notice_count;
    }

    pub fn token_of(request: *const Request) u64 {
        return request.submitted_at_ns;
    }

    /// Fails when a cancel hits something that nobody stopped.
    pub fn check_cancel(self: *Ledger, server: *const sim.Server, now_ns: u64) !void {
        const wait = if (server.work.wait) |*wait| wait else return self.check_stopped_write(server.copy.index, now_ns);
        const write = switch (wait.then) {
            .execute => |*execute| if (execute.index < fixtures.writes_count) execute.index else null,
            .copy => server.copy.index,
            .commit => null,
        };
        if (write) |index| return self.check_stopped_write(index, now_ns);
        for (self.all_requests()) |*request| {
            const is_like = if (wait.then == .commit) request.has_standby() else request.is_slow_select;
            if (is_like and self.is_stopped(request, now_ns)) return;
        }
        return error.CanceledAnother;
    }

    fn check_stopped_write(self: *Ledger, write: usize, now_ns: u64) !void {
        const owner = self.write_owners[write] orelse return error.UnknownWrite;
        try testing.expect(self.is_stopped(&self.requests[owner], now_ns));
    }

    /// Whether the program or a deadline stopped the request. What stops one statement stops its transaction, and those
    /// inside it.
    fn is_stopped(self: *Ledger, request: *const Request, now_ns: u64) bool {
        if (request.stops_at_ns <= now_ns) return true;
        for (self.all_transactions(), 0..) |*transaction, index| {
            if (transaction.stops_at_ns <= now_ns and self.is_inside(request.transaction, index)) return true;
        }
        for (self.all_requests()) |*other| {
            if (other.stops_at_ns <= now_ns and self.is_inside(request.transaction, other.transaction orelse continue)) return true;
        }
        return false;
    }

    /// Fails when an event said something false, or came late.
    pub fn check(self: *Ledger, database: *const sim.Database, cancel_wait_ns: u64) !void {
        for (database.committed[0..fixtures.changes_count]) |count| try testing.expect(count <= 1);
        for (self.all_requests()) |*request| {
            errdefer std.debug.print("{any}\n", .{request.*});
            const final = request.final orelse return error.NoFinalEvent;
            const stops_at_ns = @max(request.submitted_at_ns, request.stops_at_ns);
            // An UNLISTEN can also wait for the command before it, and the way back of a transaction for a statement of it.
            const is_nested_end = request.is_end and self.transactions[request.transaction.?].parent != null;
            const other_ns = if (request.channel == null and !is_nested_end) 0 else cancel_wait_ns;
            try testing.expect(final.at_ns <= stops_at_ns +| cancel_wait_ns +| other_ns);
            try check_rows(request, &final);
            if (request.transaction == null) try check_claim(request, final.outcome, database);
        }
        for (0..self.transactions_count) |transaction| try self.check_transaction(transaction, database);
    }

    fn check_rows(request: *const Request, final: *const Final) !void {
        const all = request.selects * fixtures.rows_count;
        try testing.expect(request.rows <= all);
        if (final.cause == null) try testing.expectEqual(all, request.rows);
        if (final.cause == null) try testing.expectEqual(request.asks_place, request.place != null);
    }

    fn check_claim(request: *const Request, outcome: core.Outcome, database: *const sim.Database) !void {
        const writes = request.writes[0..request.writes_count];
        switch (outcome) {
            .committed => for (writes) |write| try testing.expectEqual(1, database.committed[write]),
            .not_committed => for (writes) |write| try testing.expectEqual(0, database.committed[write]),
            // All of them, or none.
            .unknown => for (writes) |write| try testing.expectEqual(database.committed[writes[0]], database.committed[write]),
            .in_transaction => try testing.expect(request.transaction != null),
        }
    }

    fn check_transaction(self: *Ledger, transaction: usize, database: *const sim.Database) !void {
        const outcome = try self.check_end(transaction);
        // One that is not kept is undone alone. Else its statements commit as those of the one around it do.
        const whole = self.whole_outcome(transaction);
        for (self.all_requests()) |*request| {
            if (request.transaction != transaction or request.is_end) continue;
            errdefer std.debug.print("its transaction is {t}, and all is {t}, {any}\n", .{ outcome, whole, request.* });
            try check_statement(request, outcome);
            try check_claim(request, request.final.?.outcome, database);
            try check_claim(request, whole, database);
        }
        if (self.transactions[transaction].parent == null) try self.check_together(transaction, database);
    }

    /// What the program learned of the end of the transaction. One that it dropped is not committed.
    fn check_end(self: *Ledger, transaction: usize) !core.Outcome {
        const outcome = self.outcome_of(transaction);
        const ended = &self.transactions[transaction];
        if (ended.state == .rolled_back) try testing.expectEqual(.not_committed, outcome);
        if (ended.parent != null) try testing.expect(outcome == .in_transaction or outcome == .not_committed);
        return outcome;
    }

    fn outcome_of(self: *Ledger, transaction: usize) core.Outcome {
        for (self.all_requests()) |*request| {
            if (request.transaction == transaction and request.is_end) return request.final.?.outcome;
        }
        return .not_committed;
    }

    fn whole_outcome(self: *Ledger, transaction: usize) core.Outcome {
        var found = transaction;
        for (0..self.transactions_count) |_| {
            const outcome = self.outcome_of(found);
            if (outcome != .in_transaction) return outcome;
            found = self.transactions[found].parent.?;
        }
        unreachable;
    }

    /// All of what the transaction and those inside it kept is there, or none.
    fn check_together(self: *Ledger, transaction: usize, database: *const sim.Database) !void {
        const outcome = self.whole_outcome(transaction);
        var is_first_committed: ?bool = null;
        for (self.all_requests()) |*request| {
            if (request.is_end or request.writes_count == 0 or !self.is_inside(request.transaction, transaction)) continue;
            // One that was undone says `not_committed`, and so it is.
            if (self.whole_outcome(request.transaction.?) != outcome) continue;
            const is_committed = database.committed[request.writes[0]] == 1;
            try testing.expectEqual(is_first_committed orelse is_committed, is_committed);
            is_first_committed = is_committed;
        }
    }

    fn check_statement(request: *const Request, outcome: core.Outcome) !void {
        const final = &request.final.?;
        try testing.expect(final.outcome != .committed);
        if (final.cause == null) try testing.expectEqual(.in_transaction, final.outcome);
        // A commit holds for each statement. One can still miss rows, because its deadline came first.
        if (outcome == .committed or outcome == .in_transaction) try testing.expectEqual(.in_transaction, final.outcome);
    }
};

fn count_rows(rows: *pool_module.Rows) !usize {
    for (0..limits.event_rows_max) |count| {
        const id = try next_id(rows) orelse return count;
        try testing.expect(id > 0 and id <= fixtures.rows_count);
    }
    return error.TooManyRows;
}

fn next_id(rows: *pool_module.Rows) !?i64 {
    if (rows.internal.statement == null) return if (rows.advance()) try rows.get(i64, 0) else null;
    const row = rows.next(fixtures.Select) catch |err| {
        if (err != error.WrongStatement) return err;
        const slow = try rows.next(fixtures.SelectSlow) orelse return null;
        return slow.id;
    };
    return if (row) |found| found.id else null;
}
