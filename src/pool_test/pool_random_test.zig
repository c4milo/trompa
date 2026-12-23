//! Programs that a seed chooses, on a network that a seed breaks. `tools/fuzz_pool.zig` runs more seeds.
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const sim = @import("sim");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const ledger_module = @import("ledger.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const LogCheck = @import("log_check.zig").LogCheck;
const Draw = @import("draw.zig").Draw;
const Source = @import("credential_source.zig").Source;
const Ledger = ledger_module.Ledger;
const Network = @import("network.zig").Network;
const Request = ledger_module.Request;
const RequestOptions = pool_module.RequestOptions;
pub const Trusted = @import("trusted.zig").Trusted;

const Pool = pool_module.Pool(fixtures.random);
const never: u64 = std.math.maxInt(u64);

const Action = enum { single, dynamic, batch, script, copy, begin, statement, copy_in, commit, rollback, abandon, cancel, more, listen, notify, change_host, crash, wait };
/// How often a program does each thing.
const actions = [_]Action{ .single, .single, .dynamic, .batch, .script, .copy, .copy, .begin, .begin, .statement, .statement, .statement, .statement, .copy_in, .commit, .commit, .rollback, .abandon, .cancel, .more, .more, .listen, .notify, .notify, .change_host, .crash, .wait, .wait };

const Program = struct {
    pool: Pool,
    network: Network,
    counter: sim.random.Counter,
    config: pool_module.Config,
    draw: Draw,
    ledger: Ledger,
    log: LogCheck,
    source: Source,

    fn init(self: *Program, seed: u64, trusted: *Trusted) !void {
        self.draw = .init(seed);
        self.ledger = .{};
        self.log = .{};
        self.source = .{};
        self.counter = .{};
        self.network.init(.of(Pool, &self.pool), fixtures.answers);
        self.network.draw = .init(seed +% std.math.maxInt(u32));
        self.network.watcher = .{ .context = self, .on_cancel = on_cancel };
        self.draw_faults();
        self.draw_config();
        if (self.draw.once_in(constants.many)) {
            trusted.configure(&self.config);
            trusted.serve(&self.network);
            self.source.draw_kind(&self.draw);
            self.source.configure(&self.config);
            self.source.serve(&self.network);
        }
        try self.pool.init(&self.config, self.counter.context());
    }

    fn on_cancel(pointer: *anyopaque, server: *const sim.Server, now_ns: u64) anyerror!void {
        const self: *Program = @ptrCast(@alignCast(pointer));
        return self.ledger.check_cancel(server, now_ns);
    }

    fn draw_faults(self: *Program) void {
        const faults = &self.network.faults;
        faults.is_random = !self.draw.once_in(constants.few);
        faults.cancel_ns_max = if (self.draw.flip()) limits.delay_ns_max else limits.cancel_ns_max;
        if (self.draw.flip()) return;
        faults.connect = self.draw.below(constants.some);
        faults.crash = self.draw.below(constants.many);
        faults.silence = self.draw.below(constants.many);
    }

    fn draw_config(self: *Program) void {
        self.config = fixtures.config;
        self.config.endpoints = fixtures.endpoints[0 .. 1 + self.draw.below(fixtures.endpoints.len)];
        if (self.draw.flip()) self.config.require = .any;
        if (self.draw.flip()) self.config.connection_age_ns = fixtures.short_age_ns;
    }

    fn now(self: *const Program) u64 {
        return self.network.now_ns;
    }

    /// One thing that the program does.
    fn act(self: *Program) !void {
        switch (actions[self.draw.below(actions.len)]) {
            .single, .dynamic, .batch, .script => |action| try self.submit(action),
            .copy => try self.submit_copy(null),
            .copy_in => if (self.draw_open()) |transaction| try self.submit_copy(transaction),
            .begin => try self.begin(),
            .statement => if (self.draw_open()) |transaction| try self.submit_in(transaction),
            .commit => if (self.draw_open()) |transaction| try self.end(transaction, true),
            .rollback => if (self.draw_open()) |transaction| try self.end(transaction, false),
            .abandon => if (self.draw_open()) |transaction| self.abandon(transaction),
            .cancel => self.cancel(),
            .more => self.ask_for_more(),
            .listen => try self.listen(),
            .notify => fixtures.notify(&self.network.database, self.draw.below(fixtures.channels.len)),
            .change_host => self.change_host(),
            .crash => if (self.draw.once_in(constants.few)) self.network.crash(),
            .wait => {},
        }
    }

    fn draw_options(self: *Program) RequestOptions {
        const waits = [_]u64{ limits.delay_ns_max, fixtures.second_ns, limits.wait_ns_max, limits.wait_ns_max, limits.wait_ns_max };
        return .{
            .token = self.now(),
            .deadline_ns = self.now() + self.draw.below(waits[self.draw.below(waits.len)]),
            .flow = if (self.draw.once_in(constants.few)) .manual else .automatic,
        };
    }

    /// A statement that writes and that no request has yet, or null for a program that reads.
    fn draw_write(self: *Program) ?usize {
        const write = self.draw.below(fixtures.writes_count);
        return if (self.ledger.write_owners[write] == null) write else null;
    }

    fn submit(self: *Program, action: Action) !void {
        if (!self.ledger.has_room()) return;
        const options = self.draw_options();
        var request = self.new_request(&options);
        const handle = switch (action) {
            .single => self.submit_single(&request, &options),
            .dynamic => self.submit_dynamic(&request, &options),
            .batch => self.submit_batch(&request, &options),
            else => self.submit_script(&request, &options),
        };
        request.handle = handle catch |err| return self.expect_refusal(err);
        self.ledger.add(&request);
    }

    fn new_request(self: *Program, options: *const RequestOptions) Request {
        return .{ .handle = .none, .submitted_at_ns = self.now(), .stops_at_ns = options.deadline_ns, .is_manual = options.flow == .manual };
    }

    fn expect_refusal(self: *Program, err: anyerror) !void {
        const is_full = err == error.QueueFull and self.pool.internal.state.unused.is_empty();
        if (!is_full) return err;
    }

    fn submit_single(self: *Program, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const write = self.draw_write() orelse {
            request.selects = 1;
            request.is_slow_select = self.draw.flip();
            if (request.is_slow_select) return self.pool.submit(fixtures.SelectSlow, .{}, options, self.now());
            return self.pool.submit(fixtures.Select, .{}, options, self.now());
        };
        request.add_write(write);
        switch (write) {
            inline 0...fixtures.writes_count - 1 => |index| return self.pool.submit(fixtures.WriteStatement(index), .{ .id = index }, options, self.now()),
            else => unreachable,
        }
    }

    fn submit_dynamic(self: *Program, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const write = self.draw_write() orelse {
            request.selects = 1;
            return self.pool.submit_dynamic("SELECT items", &.{}, options, self.now());
        };
        request.add_write(write);
        var text: [limits.name_bytes_max]u8 = undefined;
        const sql = try std.fmt.bufPrint(&text, "INSERT {d}", .{write});
        return self.pool.submit_dynamic(sql, &.{.{ .int8 = 1 }}, options, self.now());
    }

    fn submit_batch(self: *Program, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const write = self.draw_write() orelse return self.submit_single(request, options);
        request.add_write(write);
        request.selects = 1;
        switch (write) {
            inline 0...fixtures.writes_count - 1 => |index| {
                const Next = fixtures.WriteStatement((index + 1) % fixtures.writes_count);
                const batch = .{ .{ fixtures.WriteStatement(index), .{ .id = 1 } }, .{ fixtures.Select, .{} }, .{ Next, .{ .id = 1 } } };
                if (self.ledger.write_owners[(index + 1) % fixtures.writes_count] != null) return self.pool.submit_batch(.{ batch[0], batch[1] }, options, self.now());
                request.add_write((index + 1) % fixtures.writes_count);
                return self.pool.submit_batch(batch, options, self.now());
            },
            else => unreachable,
        }
    }

    fn submit_script(self: *Program, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const first = self.draw_write() orelse return self.submit_single(request, options);
        const second = self.draw_write() orelse first;
        request.add_write(first);
        if (second != first) request.add_write(second);
        var text: [limits.name_bytes_max]u8 = undefined;
        const sql = if (second == first) try std.fmt.bufPrint(&text, "INSERT {d}", .{first}) else try std.fmt.bufPrint(&text, "INSERT {d}; INSERT {d}", .{ first, second });
        return self.pool.submit_script(sql, options, self.now());
    }

    /// Starts a COPY from the client that no request has yet, or one to the client.
    fn submit_copy(self: *Program, transaction: ?usize) !void {
        if (!self.ledger.has_room()) return;
        const drawn = self.draw_options();
        var request = self.new_request(&drawn);
        request.transaction = transaction;
        const id = if (transaction) |index| self.ledger.transactions[index].id else .none;
        const options: pool_module.CopyOptions = .{ .token = drawn.token, .deadline_ns = drawn.deadline_ns, .flow = drawn.flow, .transaction = id };
        const copy = self.draw.below(copy_fixtures.copies_count);
        const place = fixtures.writes_count + copy;
        const is_from_client = self.ledger.write_owners[place] == null;
        if (is_from_client) request.add_write(place) else request.selects = 1;
        if (is_from_client) request.copy = copy;
        const handle = if (is_from_client) copy_fixtures.submit(&self.pool, copy, &options, self.now()) else self.pool.submit_copy(copy_fixtures.copy_out, &options, self.now());
        request.handle = handle catch |err| return self.expect_refusal(err);
        self.ledger.add(&request);
    }

    /// Gives some rows to a COPY, or none, or the last ones.
    fn give_data(self: *Program, handle: pool_module.Handle, writer: *pool_module.CopyWriter) !void {
        const request = try self.ledger.find(handle);
        for (0..self.draw.below(constants.few)) |_| {
            if (!try copy_fixtures.put(writer, request.copy.?)) break;
            request.given += 1;
        }
        if (request.given == 0 or !self.draw.once_in(constants.few)) return;
        request.is_finished = true;
        writer.finish();
    }

    fn begin(self: *Program) !void {
        if (self.ledger.transactions_count == self.ledger.transactions.len) return;
        const deadline_ns = self.now() + self.draw.below(limits.wait_ns_max);
        const is_read_only = self.draw.once_in(constants.some);
        const id = self.pool.begin(&.{ .deadline_ns = deadline_ns, .is_read_only = is_read_only }, self.now()) catch |err| return self.expect_refusal(err);
        self.ledger.add_transaction(&.{ .id = id, .stops_at_ns = deadline_ns });
    }

    /// The place of a transaction that the program has not ended.
    fn draw_open(self: *Program) ?usize {
        if (self.ledger.transactions_count == 0) return null;
        const index = self.draw.below(self.ledger.transactions_count);
        return if (self.ledger.transactions[index].state == .open) index else null;
    }

    fn submit_in(self: *Program, transaction: usize) !void {
        if (!self.ledger.has_room()) return;
        const id = self.ledger.transactions[transaction].id;
        const options = self.draw_options();
        var request = self.new_request(&options);
        request.transaction = transaction;
        request.handle = self.submit_statement(id, &request, &options) catch |err| return self.expect_refusal(err);
        self.ledger.add(&request);
    }

    fn submit_statement(self: *Program, id: pool_module.Transaction, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const write = self.draw_write() orelse {
            request.selects = 1;
            return self.pool.submit_in(id, fixtures.Select, .{}, options, self.now());
        };
        request.add_write(write);
        switch (write) {
            inline 0...fixtures.writes_count - 1 => |index| return self.pool.submit_in(id, fixtures.WriteStatement(index), .{ .id = index }, options, self.now()),
            else => unreachable,
        }
    }

    fn end(self: *Program, index: usize, is_commit: bool) !void {
        if (!self.ledger.has_room()) return;
        const transaction = &self.ledger.transactions[index];
        const options = self.draw_options();
        var request = self.new_request(&options);
        request.transaction = index;
        request.is_end = true;
        request.handle = if (is_commit) try self.pool.commit(transaction.id, &options, self.now()) else try self.pool.rollback(transaction.id, &options, self.now());
        transaction.state = if (is_commit) .committing else .rolled_back;
        transaction.stops_at_ns = never;
        self.ledger.add(&request);
    }

    fn abandon(self: *Program, index: usize) void {
        const transaction = &self.ledger.transactions[index];
        transaction.state = .rolled_back;
        self.pool.abandon(transaction.id, self.now());
    }

    fn cancel(self: *Program) void {
        const count = self.ledger.requests_count;
        if (count == 0) return;
        const request = &self.ledger.requests[self.draw.below(count)];
        const is_canceled = self.pool.cancel(request.handle, self.now());
        if (is_canceled) request.stops_at_ns = @min(request.stops_at_ns, self.now());
    }

    fn listen(self: *Program) !void {
        if (!self.ledger.has_room()) return;
        const channel = self.draw.below(fixtures.channels.len);
        var request = self.new_request(&.{ .deadline_ns = never });
        request.channel = channel;
        request.handle = self.pool.listen(fixtures.channels[channel], &.{ .token = self.now() }, self.now()) catch |err| {
            if (err != error.AlreadyListening) return self.expect_refusal(err);
            return testing.expect(self.ledger.listener_of(channel) != null);
        };
        self.ledger.add(&request);
    }

    fn ask_for_more(self: *Program) void {
        for (self.ledger.all_requests()) |*request| {
            if ((request.is_manual or request.copy != null) and request.final == null) _ = self.pool.more(request.handle);
        }
    }

    fn change_host(self: *Program) void {
        const host = &self.network.hosts[self.draw.below(self.network.hosts.len)];
        const kinds = [_]@TypeOf(host.kind){ .up, .up, .down, .silent, .mute };
        host.kind = kinds[self.draw.below(kinds.len)];
        host.options.is_standby = self.draw.once_in(constants.few);
    }

    /// Takes each event that is there. The slices of one are valid while the pool goes on.
    fn take_events(self: *Program) !void {
        for (0..limits.rounds_max) |_| {
            const event = self.pool.take() orelse return self.log.take_all(&self.pool, self.now());
            const at_ns = self.now();
            self.network.is_quiet = false;
            if (self.draw.once_in(constants.few)) _ = try self.network.step(at_ns);
            if (event.kind == .credential_wanted) {
                try self.log.take_all(&self.pool, self.now());
                try self.source.take_wanted(&self.log, at_ns);
                continue;
            }
            try self.ledger.take(&event, &self.network.database, at_ns);
            if (event.kind == .copy_writable) try self.give_data(event.handle, event.kind.copy_writable);
        }
        return error.TooManyEvents;
    }

    /// No two handshakes share their memory.
    fn check_rooms(self: *const Program) !void {
        var used: [fixtures.random.connections + 1]bool = @splat(false);
        for (&self.pool.internal.connections) |*slot| {
            const room = slot.room orelse continue;
            try testing.expect(!used[room] and (slot.is_canceler or self.pool.internal.is_room_used[room]));
            used[room] = true;
        }
    }

    /// Each server works from now on, and nothing is lost.
    fn heal(self: *Program) void {
        self.network.faults = .{};
        for (&self.network.hosts) |*host| {
            host.kind = .up;
            host.options.is_standby = false;
        }
    }

    /// Runs until each request has ended and each connection is idle.
    fn settle(self: *Program) !void {
        const until_ns = self.now() + limits.settle_ns_max;
        for (0..fixtures.channels.len) |channel| fixtures.notify(&self.network.database, channel);
        for (0..limits.rounds_max) |_| {
            try self.take_events();
            try self.source.answer(&self.pool, &self.log);
            self.ask_for_more();
            self.network.is_quiet = false;
            if (self.ledger.is_settled(&self.network.database) and self.pool.status().idle == fixtures.random.connections) return;
            if (self.now() == until_ns) return error.NeverSettled;
            _ = try self.network.step(until_ns);
        }
        return error.Stuck;
    }

    fn close(self: *Program) !void {
        self.pool.close(self.now());
        self.network.is_quiet = false;
        const until_ns = self.now() + limits.close_ns_max;
        for (0..limits.rounds_max) |_| {
            try self.take_events();
            if (self.pool.closed()) break try self.log.finish();
            if (self.now() == until_ns) return error.NeverClosed;
            _ = try self.network.step(until_ns);
        } else return error.Stuck;
        try self.network.end_servers();
    }

    /// Nothing is left of the pool but the transactions that the program did not end.
    fn check(self: *Program) !void {
        try self.ledger.check(&self.network.database, self.config.cancel_wait_ns);
        var open: usize = 0;
        for (self.ledger.all_transactions()) |*transaction| open += @intFromBool(transaction.state == .open);
        for (&self.pool.internal.requests) |*slot| {
            if (slot.phase == .free) continue;
            open = std.math.sub(usize, open, 1) catch return error.SlotLost;
        }
        try testing.expectEqual(0, open);
        for (&self.pool.internal.is_room_used) |is_used| try testing.expect(!is_used);
    }
};

/// Fails when a program hears something false, or when it waits for ever. Returns the trace of the run.
pub fn run_seed(seed: u64, trusted: *Trusted) !u64 {
    errdefer std.debug.print("the seed is {d}\n", .{seed});
    var program: Program = undefined;
    try program.init(seed, trusted);
    // The time between two calls is short in some programs, and long in others.
    const paces_ns = [_]u64{ 1, limits.delay_ns_max, fixtures.second_ns, limits.think_ns_max };
    const think_ns = paces_ns[program.draw.below(paces_ns.len)];
    for (0..program.draw.below(limits.program_steps_max)) |_| {
        try program.act();
        try program.source.act(&program.pool, &program.network, &program.draw, &program.log);
        program.network.is_quiet = false;
        _ = try program.network.step(program.now() + program.draw.below(think_ns));
        try program.take_events();
        try program.check_rooms();
    }
    if (!program.draw.once_in(constants.few)) {
        program.heal();
        try program.settle();
    }
    try program.close();
    try program.check();
    return program.ledger.trace;
}

const seeds: u64 = 1_000;
const repeated_seeds: u64 = 20;

test "no program hears something false, and each request ends" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    for (0..seeds) |seed| _ = try run_seed(seed, &trusted);
}

test "one seed gives one run" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    for (0..repeated_seeds) |seed| try testing.expectEqual(try run_seed(seed, &trusted), try run_seed(seed, &trusted));
}
