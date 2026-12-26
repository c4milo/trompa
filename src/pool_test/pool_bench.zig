//! A pool on a network, for the tests of one rule each. It keeps what each request came to.
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const log_check = @import("log_check.zig");
const Network = @import("network.zig").Network;
const replication_fixtures = @import("connection_test").replication_fixtures;
const Event = pool_module.Event;
const Handle = pool_module.Handle;
const RequestOptions = pool_module.RequestOptions;

pub const second_ns = fixtures.second_ns;

/// What one request came to.
pub const Final = struct { handle: Handle, cause: ?core.Cause = null, outcome: core.Outcome };

/// Why a request found no connection: which endpoint failed last, and how.
pub const NoConnection = struct { endpoint: u8 = 0, cause: pool_module.ConnectCause, code: ?core.SqlState = null };

/// What a program got from its pool since the last look.
pub const Record = struct {
    finals: [limits.program_requests_max]Final = undefined,
    finals_count: usize = 0,
    /// When the last request ended.
    ended_at_ns: u64 = 0,
    rows_count: usize = 0,
    /// What the last request says that it did.
    rows_affected: u64 = 0,
    constraint: [limits.name_bytes_max]u8 = undefined,
    constraint_len: usize = 0,
    warnings: usize = 0,
    /// Where the last server was after its request, how much of the log it saw, and what it is.
    position: ?pool_module.Position = null,
    place: i64 = 0,
    server: ?pool_module.ServerRole = null,
    span: pool_module.Span = undefined,
    endpoint: ?u8 = null,
    /// The count of the `copy_writable` events, and what the program writes at each.
    writable_count: usize = 0,
    give: ?*const fn (*Record, *pool_module.CopyWriter) anyerror!void = null,

    /// What each `listen` said since the last check.
    listen_events: [limits.listen_events_max]ListenEvent = undefined,
    listen_event_count: usize = 0,

    /// What a program has of a replication, and the count of the `replicating` events. The program confirms each commit that
    /// it has stored, or none.
    program: replication_fixtures.Program = .{},
    stored: ?pool_module.Position = null,
    confirms: bool = true,
    replicating_count: usize = 0,
    /// The last slot that a program made, with the name of its snapshot.
    slot_made: ?pool_module.Position = null,
    snapshot: [limits.name_bytes_max]u8 = undefined,
    snapshot_len: usize = 0,
    /// What ended the last request that failed.
    failure_code: ?core.SqlState = null,
    /// Why each request in `finals` found no connection.
    no_connection: [limits.program_requests_max]?NoConnection = undefined,
    table: [limits.table_name_bytes_max]u8 = undefined,
    table_len: usize = 0,

    /// The `credential_wanted` events, and when the last one came.
    asks: usize = 0,
    asked_at_ns: u64 = 0,

    fn record_listen_event(self: *Record, event: *const Event, notice: ?usize) void {
        self.listen_events[self.listen_event_count] = .{ .handle = event.handle, .notice = notice };
        self.listen_event_count += 1;
    }

    /// These came in this order since the last call.
    pub fn expect_listen_events(self: *Record, expected: []const ListenEvent) !void {
        try testing.expectEqualSlices(ListenEvent, expected, self.listen_events[0..self.listen_event_count]);
        self.listen_event_count = 0;
    }

    fn keep(self: *Record, event: *const Event, now_ns: u64) !void {
        const final = &self.finals[self.finals_count];
        switch (event.kind) {
            .rows => |rows| return self.count_rows(rows),
            .copy_data => |reader| return self.count_lines(reader),
            .copy_writable => |writer| {
                self.writable_count += 1;
                return if (self.give) |give| give(self, writer);
            },
            .credential_wanted => {
                try testing.expect(event.handle == .none and event.token == 0);
                self.asks += 1;
                self.asked_at_ns = now_ns;
                return;
            },
            .listening => return self.record_listen_event(event, null),
            .replicating => {
                self.replicating_count += 1;
                return self.program.start_session();
            },
            .slot_made => |*made| {
                try testing.expectEqual(null, self.slot_made);
                self.slot_made = made.position;
                self.snapshot_len = made.snapshot.len;
                @memcpy(self.snapshot[0..made.snapshot.len], made.snapshot);
                return;
            },
            .change => |change| {
                self.stored = try self.program.take(change);
                return;
            },
            .notification => |notification| {
                try testing.expectEqual(fixtures.other_session, notification.process_id);
                return self.record_listen_event(event, try fixtures.place_of(notification.payload));
            },
            .done => |*done| {
                self.no_connection[self.finals_count] = null;
                final.* = .{ .handle = event.handle, .outcome = done.outcome };
                self.rows_affected = done.rows_affected;
                self.position = done.position;
                self.keep_server(done.span);
                self.warnings += @intFromBool(done.warning != null);
            },
            .failed => |*failed| {
                final.* = .{ .handle = event.handle, .cause = failed.cause, .outcome = failed.outcome };
                self.keep_server(failed.span);
                self.keep_failure(failed);
            },
        }
        self.ended_at_ns = now_ns;
        self.finals_count += 1;
    }

    fn take_confirmable(self: *Record) ?pool_module.Position {
        defer self.stored = null;
        return if (self.confirms) self.stored else null;
    }

    fn keep_server(self: *Record, span: *const pool_module.Span) void {
        self.span = span.*;
        self.server = span.server;
        self.endpoint = span.endpoint;
    }

    fn count_rows(self: *Record, rows: *pool_module.Rows) !void {
        if (rows.internal.statement) |statement| if (statement.sql.ptr == fixtures.SelectPlace.description.sql.ptr) {
            self.place = (try rows.next(fixtures.SelectPlace)).?.place;
            return testing.expectEqual(null, try rows.next(fixtures.SelectPlace));
        };
        for (0..limits.event_rows_max) |_| {
            const row = if (rows.internal.statement == null)
                if (rows.advance()) fixtures.Select.Row{ .id = try rows.get(i64, 0) } else null
            else
                try rows.next(fixtures.Select);
            try testing.expect((row orelse return).id > 0);
            self.rows_count += 1;
        }
        return error.TooManyRows;
    }

    fn count_lines(self: *Record, reader: *pool_module.CopyReader) !void {
        for (0..limits.event_rows_max) |_| {
            _ = reader.next() orelse return;
            self.rows_count += 1;
        }
        return error.TooManyRows;
    }

    fn keep_failure(self: *Record, failed: *const pool_module.Failure) void {
        self.failure_code = if (failed.server) |server| server.sqlstate else null;
        self.no_connection[self.finals_count] = if (failed.connect) |connect|
            .{ .endpoint = connect.endpoint, .cause = connect.cause, .code = if (connect.server) |server| server.sqlstate else null }
        else
            null;
        const table = failed.table orelse "";
        self.table_len = table.len;
        @memcpy(self.table[0..table.len], table);
        const server = failed.server orelse return;
        const constraint = server.constraint orelse "";
        self.constraint_len = constraint.len;
        @memcpy(self.constraint[0..constraint.len], constraint);
    }

    fn print(self: *const Record) void {
        for (self.finals[0..self.finals_count]) |*final| {
            std.debug.print("{d}: {?t}, {t}\n", .{ @intFromEnum(final.handle), final.cause, final.outcome });
        }
    }

    /// These requests ended in this order since the last call, and no other one did.
    fn expect_finals(self: *Record, expected: []const Final) !void {
        errdefer self.print();
        try testing.expectEqual(expected.len, self.finals_count);
        for (expected, self.finals[0..self.finals_count]) |*wanted, *final| try testing.expectEqual(wanted.*, final.*);
        self.finals_count = 0;
    }
};

/// An event of a `listen`: its notice, or none for `listening`.
pub const ListenEvent = struct { handle: Handle, notice: ?usize = null };

/// A pool with its network. The functions below do the work, whatever the options are.
pub fn Bench(comptime options: pool_module.Options) type {
    return struct {
        const Self = @This();
        const Pool = pool_module.Pool(options);
        const Transaction = pool_module.Transaction;

        pool: Pool,
        network: Network,
        counter: sim.random.Counter,
        record: Record,
        log: log_check.LogCheck,

        /// Makes the pool and its network. No connection starts before `run_for`.
        pub fn init(self: *Self, config: *const pool_module.Config) !void {
            // A Debug build can give each bench of a function its own place on the stack, those of an `inline for` too. Two of
            // them are more than macOS gives a program, and there the test only crashes.
            const stack_bytes = @intFromPtr(self) + @sizeOf(Self) -| @frameAddress();
            if (stack_bytes > limits.stack_bytes_max) return error.TestHoldsTwoBenches;
            self.record = .{};
            self.log = .{};
            self.counter = .{};
            self.network.init(.of(Pool, &self.pool), fixtures.answers);
            try self.pool.init(config, self.counter.context());
        }

        /// Starts the pool, and waits until each connection is idle.
        pub fn start(self: *Self, config: *const pool_module.Config) !void {
            return self.start_with(config, fixtures.answers);
        }

        /// The same, with servers that have another script.
        pub fn start_with(self: *Self, config: *const pool_module.Config, script: []const sim.Answer) !void {
            try self.init(config);
            self.network.script = script;
            try self.run_for(0);
            try testing.expectEqual(options.connections, self.pool.status().idle);
            try testing.expectEqual(options.replica_connections, self.pool.status().replicas.idle);
        }

        /// Runs until nothing more happens in the next `ns`.
        pub fn run_for(self: *Self, ns: u64) !void {
            return run_bench(self, ns);
        }

        /// Runs the network and the pool, but the program takes no event.
        pub fn run_untaken(self: *Self, ns: u64) !void {
            const until_ns = self.network.now_ns + ns;
            self.network.is_quiet = false;
            for (0..constants.untaken_rounds) |_| _ = try self.network.step(until_ns);
        }

        /// The pool sends what waits, and no answer comes back yet.
        pub fn send_waiting(self: *Self) !void {
            self.network.is_quiet = false;
            _ = try self.network.step(self.network.now_ns);
        }

        /// Runs until a server has what the first login shows, and its answer is not there yet.
        pub fn run_until_shown(self: *Self) !void {
            for (0..limits.rounds_max) |_| {
                if (self.pool.internal.connections[0].has_session and self.pool.internal.connections[0].connection.has_shown_credential()) return;
                self.network.is_quiet = false;
                _ = try self.network.step(self.network.now_ns + second_ns);
            }
            return error.Stuck;
        }

        /// Returns whether there was one.
        pub fn take_events(self: *Self) !bool {
            return take_all(self);
        }

        pub fn within(self: *const Self, ns: u64) RequestOptions {
            return .{ .deadline_ns = self.network.now_ns + ns };
        }

        /// A statement with its deadline in `ns`.
        pub fn submit(self: *Self, comptime S: type, parameters: S.Parameters, ns: u64) !Handle {
            return self.pool.submit(S, parameters, &self.within(ns), self.network.now_ns);
        }

        pub fn begin(self: *Self, ns: u64) !Transaction {
            return self.pool.begin(&.{ .deadline_ns = self.network.now_ns + ns }, self.network.now_ns);
        }

        pub fn begin_in(self: *Self, transaction: Transaction) !Transaction {
            return self.pool.begin_in(transaction, self.network.now_ns);
        }

        pub fn submit_in(self: *Self, transaction: Transaction, comptime S: type, parameters: S.Parameters, ns: u64) !Handle {
            return self.pool.submit_in(transaction, S, parameters, &self.within(ns), self.network.now_ns);
        }

        pub fn commit(self: *Self, transaction: Transaction, ns: u64) !Handle {
            return self.pool.commit(transaction, &self.within(ns), self.network.now_ns);
        }

        pub fn rollback(self: *Self, transaction: Transaction, ns: u64) !Handle {
            return self.pool.rollback(transaction, &self.within(ns), self.network.now_ns);
        }

        pub fn expect_finals(self: *Self, expected: []const Final) !void {
            return self.record.expect_finals(expected);
        }

        pub fn expect_committed(self: *const Self, expected: []const u32) !void {
            try testing.expectEqualSlices(u32, expected, self.network.database.committed[0..expected.len]);
        }

        /// The connections that the servers saw since the start, those with a cancel too.
        pub fn sessions_started(self: *const Self) u32 {
            return self.network.last_process_id;
        }

        /// The pool closes. Each slot of a request is free then, but for those of `open` transactions, which the
        /// program never ended.
        pub fn finish(self: *Self, open: usize) !void {
            return finish_bench(self, open);
        }
    };
}

fn run_bench(bench: anytype, ns: u64) !void {
    const network = &bench.network;
    const until_ns = network.now_ns + ns;
    for (0..limits.rounds_max) |round| {
        const steps = network.steps;
        const had_event = try take_all(bench);
        if (had_event or round == 0) network.is_quiet = false;
        _ = try network.step(until_ns);
        const is_done = network.now_ns == until_ns and (bench.pool.deadline() orelse std.math.maxInt(u64)) > until_ns;
        if (is_done and !had_event and network.steps == steps) return;
    }
    return error.Stuck;
}

fn take_all(bench: anytype) !bool {
    var had_event = false;
    for (0..limits.rounds_max) |_| {
        const event = bench.pool.take() orelse break;
        had_event = true;
        try log_check.check_span(&event.kind, bench.network.now_ns);
        try bench.record.keep(&event, bench.network.now_ns);
        if (bench.record.take_confirmable()) |position| try bench.pool.confirm(event.handle, position);
    } else return error.TooManyEvents;
    try bench.log.take_all(&bench.pool, bench.network.now_ns);
    return had_event;
}

fn finish_bench(bench: anytype, open: usize) !void {
    const pool = &bench.pool;
    pool.close(bench.network.now_ns);
    for (0..limits.rounds_max) |_| {
        const had_event = try take_all(bench);
        if (pool.closed() and !had_event) break;
        bench.network.is_quiet = false;
        _ = try bench.network.step(bench.network.now_ns + second_ns);
    } else return error.Stuck;
    try bench.log.take_all(pool, bench.network.now_ns);
    try bench.log.finish();
    try bench.network.end_servers();
    var held: usize = 0;
    for (&pool.internal.requests) |*slot| held += @intFromBool(slot.phase != .free);
    try testing.expectEqual(open, held);
    for (&pool.internal.is_handshake_used) |is_used| try testing.expect(!is_used);
}
