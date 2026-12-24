//! A program that a seed chooses, on a network that a seed breaks. `pool_random_test.zig` runs it.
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
const Host = @import("network.zig").Host;
const Network = @import("network.zig").Network;
const RandomPool = @import("random_pool.zig").RandomPool;
const RandomReplication = @import("random_replication.zig").RandomReplication;
const ThoroughPool = @import("random_pool.zig").ThoroughPool;
const Request = ledger_module.Request;
const RequestOptions = pool_module.RequestOptions;
const Trusted = @import("trusted.zig").Trusted;

const never: u64 = std.math.maxInt(u64);

const Action = enum { single, dynamic, batch, script, copy, begin, statement, copy_in, commit, rollback, abandon, cancel, more, listen, notify, change_host, apply, promote, crash, wait };
/// How often a program does each thing.
const actions = [_]Action{ .single, .single, .dynamic, .batch, .script, .copy, .copy, .begin, .begin, .statement, .statement, .statement, .statement, .copy_in, .commit, .commit, .rollback, .abandon, .cancel, .more, .more, .listen, .notify, .notify, .change_host, .apply, .promote, .crash, .wait, .wait };

pub const Program = struct {
    pool: RandomPool,
    thorough: ThoroughPool,
    network: Network,
    counter: sim.random.Counter,
    config: pool_module.Config,
    draw: Draw,
    ledger: Ledger,
    log: LogCheck,
    source: Source,
    replication: RandomReplication,

    /// With `is_thorough`, each turn of the pool looks at each connection.
    pub fn init(self: *Program, seed: u64, is_thorough: bool, trusted: *Trusted) !void {
        self.pool = if (seed & 1 == 0) .{ .without_replicas = undefined } else .{ .with_replicas = undefined };
        self.draw = .init(seed);
        self.ledger = .{};
        self.log = .{};
        self.source = .{};
        self.replication = .{};
        self.counter = .{};
        self.thorough = .{ .pool = &self.pool };
        self.network.init(if (is_thorough) .of(ThoroughPool, &self.thorough) else .of(RandomPool, &self.pool), fixtures.answers);
        self.network.draw = .init(seed +% std.math.maxInt(u32));
        RandomReplication.serve(&self.network.database.log);
        self.network.watcher = .{ .context = self, .on_cancel = on_cancel };
        self.draw_faults();
        self.draw_config();
        if (self.has_replicas()) for (self.network.hosts[1..]) |*host| self.make_standby(host);
        if (self.draw.once_in(constants.many)) {
            trusted.configure(&self.config);
            trusted.serve(&self.network);
            self.source.draw_kind(&self.draw);
            self.source.configure(&self.config);
            self.source.serve(&self.network);
        }
        try self.pool.init(&self.config, self.counter.context());
    }

    fn has_replicas(self: *const Program) bool {
        return self.pool == .with_replicas;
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
        if (!self.has_replicas() and self.draw.flip()) self.config.require = .any;
        if (self.has_replicas() and self.draw.once_in(constants.few)) self.config.without_replica = .wait;
        if (self.draw.flip()) self.config.connection_age_ns = fixtures.short_age_ns;
        if (self.draw.once_in(constants.few)) self.config.session_sql = fixtures.quiet_session_sql;
    }

    pub fn now(self: *const Program) u64 {
        return self.network.now_ns;
    }

    /// One thing that the program does.
    pub fn act(self: *Program) !void {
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
            .apply => self.apply(),
            .promote => if (self.draw.once_in(constants.few)) self.network.promote(self.draw.below(self.network.hosts.len)),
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
            .server = self.draw_server(),
            .after = self.draw_position(),
            .wants_position = self.draw.flip(),
        };
    }

    fn draw_server(self: *Program) pool_module.ServerRole {
        return if (self.draw.once_in(constants.few)) .replica else .primary;
    }

    /// A place in the log that the program knows of.
    fn draw_position(self: *Program) ?pool_module.Position {
        return if (self.config.require == .primary and self.draw.flip()) self.ledger.position else null;
    }

    /// A read, on any server more often than a write.
    fn draw_read(self: *Program, request: *Request) enum { items, slow_items, place } {
        request.asks_place = self.draw.flip();
        if (request.asks_place) return .place;
        request.selects = 1;
        request.is_slow_select = request.transaction == null and self.draw.flip();
        return if (request.is_slow_select) .slow_items else .items;
    }

    /// A statement that writes and that no request has yet, or null for a program that reads.
    fn draw_write(self: *Program) ?usize {
        const write = self.draw.below(fixtures.writes_count);
        return if (self.ledger.write_owners[write] == null) write else null;
    }

    fn submit(self: *Program, action: Action) !void {
        if (!self.ledger.has_space()) return;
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
        return .{ .handle = .none, .submitted_at_ns = self.now(), .stops_at_ns = options.deadline_ns, .is_manual = options.flow == .manual, .after = options.after, .wants_position = options.wants_position };
    }

    fn expect_refusal(self: *Program, err: anyerror) !void {
        const is_full = err == error.QueueFull and self.pool.state().unused.is_empty();
        if (!is_full) return err;
    }

    fn submit_single(self: *Program, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const write = self.draw_write() orelse switch (self.draw_read(request)) {
            inline else => |read| {
                const S = switch (read) {
                    .items => fixtures.Select,
                    .slow_items => fixtures.SelectSlow,
                    .place => fixtures.SelectPlace,
                };
                return self.pool.submit(S, .{}, options, self.now());
            },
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
        if (!self.ledger.has_space()) return;
        const drawn = self.draw_options();
        var request = self.new_request(&drawn);
        request.transaction = transaction;
        request.wants_position = false;
        const id = if (transaction) |index| self.ledger.transactions[index].id else .none;
        const options: pool_module.CopyOptions = .{ .token = drawn.token, .deadline_ns = drawn.deadline_ns, .flow = drawn.flow, .server = drawn.server, .transaction = id };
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
        const begin_options: pool_module.BeginOptions = .{ .deadline_ns = deadline_ns, .is_read_only = is_read_only, .server = self.draw_server(), .after = self.draw_position() };
        const id = self.pool.begin(&begin_options, self.now()) catch |err| return self.expect_refusal(err);
        self.ledger.add_transaction(&.{ .id = id, .stops_at_ns = deadline_ns, .after = begin_options.after });
    }

    /// The place of a transaction that the program has not ended.
    fn draw_open(self: *Program) ?usize {
        if (self.ledger.transactions_count == 0) return null;
        const index = self.draw.below(self.ledger.transactions_count);
        return if (self.ledger.transactions[index].state == .open) index else null;
    }

    fn submit_in(self: *Program, transaction: usize) !void {
        if (!self.ledger.has_space()) return;
        const id = self.ledger.transactions[transaction].id;
        const options = self.draw_options();
        var request = self.new_request(&options);
        request.transaction = transaction;
        request.after = self.ledger.transactions[transaction].after;
        request.wants_position = false;
        request.handle = self.submit_statement(id, &request, &options) catch |err| return self.expect_refusal(err);
        self.ledger.add(&request);
    }

    fn submit_statement(self: *Program, id: pool_module.Transaction, request: *Request, options: *const RequestOptions) !pool_module.Handle {
        const write = self.draw_write() orelse {
            if (self.draw_read(request) == .place) return self.pool.submit_in(id, fixtures.SelectPlace, .{}, options, self.now());
            return self.pool.submit_in(id, fixtures.Select, .{}, options, self.now());
        };
        request.add_write(write);
        switch (write) {
            inline 0...fixtures.writes_count - 1 => |index| return self.pool.submit_in(id, fixtures.WriteStatement(index), .{ .id = index }, options, self.now()),
            else => unreachable,
        }
    }

    fn end(self: *Program, index: usize, is_commit: bool) !void {
        if (!self.ledger.has_space()) return;
        const transaction = &self.ledger.transactions[index];
        const options = self.draw_options();
        var request = self.new_request(&options);
        request.transaction = index;
        request.is_end = true;
        request.wants_position = options.wants_position and is_commit;
        request.handle = if (is_commit) try self.pool.commit(transaction.id, &options, self.now()) else try self.pool.rollback(transaction.id, &options, self.now());
        transaction.state = if (is_commit) .committing else .rolled_back;
        // The cancel of its last statement can still be on its way when its time was over before this.
        if (transaction.stops_at_ns > self.now()) transaction.stops_at_ns = never;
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
        if (!self.ledger.has_space()) return;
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
        const is_standby = if (self.has_replicas()) self.draw.flip() else self.draw.once_in(constants.few);
        if (is_standby) self.make_standby(host) else host.options.is_standby = false;
    }

    fn make_standby(self: *Program, host: *Host) void {
        host.options.is_standby = true;
        const applied = self.draw.below(self.network.database.position + 1);
        // A server that goes back in the log starts again, so it has no session from before.
        host.applied = if (self.network.has_session(host)) @max(host.applied, applied) else applied;
    }

    /// A standby applies more of the log.
    fn apply(self: *Program) void {
        const host = &self.network.hosts[self.draw.below(self.network.hosts.len)];
        host.applied = @max(host.applied, self.draw.below(self.network.database.position + 1));
    }

    /// Takes each event that is there. The slices of one are valid while the pool goes on.
    pub fn take_events(self: *Program) !void {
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
            if (event.handle == self.replication.handle) {
                self.ledger.note(&event, at_ns);
                try self.replication.take(&event, &self.network.database.log, at_ns);
                continue;
            }
            try self.ledger.take(&event, &self.network.database, at_ns);
            if (event.kind == .copy_writable) try self.give_data(event.handle, event.kind.copy_writable);
        }
        return error.TooManyEvents;
    }

    /// No two handshakes share their memory.
    pub fn check_handshakes(self: *Program) !void {
        var used: [RandomPool.handshakes_max]bool = @splat(false);
        const memory = &self.pool.state().memory;
        for (self.pool.state().connections.all()) |*slot| {
            const handshake = slot.handshake orelse continue;
            try testing.expect(!used[handshake] and (slot.is_canceler or memory.is_handshake_used[handshake]));
            used[handshake] = true;
        }
    }

    /// Each server works from now on, and nothing is lost. The first one is the primary, after a new start of each when
    /// the pool has replicas.
    pub fn heal(self: *Program) void {
        self.network.faults = .{};
        if (self.has_replicas()) self.network.crash();
        for (&self.network.hosts, 0..) |*host, index| {
            host.kind = .up;
            host.options.is_standby = self.has_replicas() and index > 0;
        }
    }

    fn is_healed(self: *const Program) bool {
        const status = self.pool.status();
        const sizes = self.pool.sizes();
        const replicas_max = if (self.config.endpoints.len > 1) sizes.replica_connections else 0;
        return status.idle == sizes.connections and status.replicas.idle == replicas_max;
    }

    fn is_settled(self: *Program) bool {
        const database = &self.network.database;
        return self.ledger.is_settled(database) and self.replication.is_settled(&database.log) and self.is_healed();
    }

    /// Runs until each request has ended and each connection is idle.
    pub fn settle(self: *Program) !void {
        const until_ns = self.now() + limits.settle_ns_max;
        for (0..fixtures.channels.len) |channel| fixtures.notify(&self.network.database, channel);
        for (0..limits.rounds_max) |_| {
            try self.take_events();
            try self.source.answer(&self.pool, &self.log);
            try self.replication.confirm(&self.pool);
            self.ask_for_more();
            self.network.is_quiet = false;
            if (self.is_settled()) return;
            if (self.now() == until_ns) return error.NeverSettled;
            _ = try self.network.step(until_ns);
        }
        return error.Stuck;
    }

    pub fn close(self: *Program) !void {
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
    pub fn check(self: *Program) !void {
        try self.ledger.check(&self.network.database, self.config.cancel_wait_ns);
        try self.replication.check(&self.network.database.log);
        try testing.expectEqual(.none, self.replication.handle);
        var open: usize = 0;
        for (self.ledger.all_transactions()) |*transaction| open += @intFromBool(transaction.state == .open);
        for (self.pool.state().memory.requests) |*slot| {
            if (slot.phase == .free) continue;
            open = std.math.sub(usize, open, 1) catch return error.SlotLost;
        }
        try testing.expectEqual(0, open);
        for (self.pool.state().memory.is_handshake_used) |is_used| try testing.expect(!is_used);
    }
};
