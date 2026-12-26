//! Joins a replication with a simulated server, one connection after the other, until the program has each change. A test
//! sets the byte where the first connection is cut or ends.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const value = @import("value");
const fixtures = @import("replication_fixtures.zig");
const limits = @import("limits.zig");
const Connection = connection.Connection;
const LogTable = sim.replication_log.LogTable;
const Position = core.Position;
const Replication = connection.Replication;

const input_bytes: usize = 512;
const output_bytes: usize = connection.limits.replication_command_bytes_max;
/// The bytes of log that another database writes after each transaction.
const quiet_bytes: u64 = 100;

pub const Options = struct {
    /// Of the first session. The others move their bytes at once.
    to_server: sim.Stream = .{},
    to_client: sim.Stream = .{},
    /// What the server sends between its messages.
    interruption: []const u8 = "",
    /// The program confirms a commit, or it stores all and confirms nothing.
    confirms: bool = true,
    accepts_unlimited_log: bool = false,
    after: ?Position = null,
    /// The program lists no table, and it learns them from the server.
    takes_any_table: bool = false,
    /// The transactions that are in the log before the first session.
    early: usize = 2,
    /// The bytes of the server's stream that change on their way.
    changed_at: ?usize = null,
    changed_with: u8 = 0,
    /// The first session ends when the program has stored so many transactions, and `between` then changes the log.
    lose_after: ?usize = null,
    between: ?*const fn (*sim.replication_log.Log) void = null,
};

pub const Link = struct {
    options: Options,
    database: sim.Database,
    server: sim.Server = undefined,
    replication: Replication = undefined,
    links: [tables.len]connection.TableLink = undefined,
    places: [places_max]u16 = undefined,
    connection: Connection = undefined,
    program: fixtures.Program = .{},
    input: [input_bytes]u8 = undefined,
    output: [output_bytes]u8 = undefined,
    sessions: usize = 0,
    committed: usize = 0,
    has_changes: bool = false,
    closed: ?connection.CloseCause = null,
    closed_by: ?core.SqlState = null,

    const tables = [_]*const value.replicated.Table{ &fixtures.Items.table, &fixtures.Tags.table };
    const places_max: usize = connection.TableLink.columns_len(tables[0]) + connection.TableLink.columns_len(tables[1]);

    /// A log with a slot and a publication, and no transaction.
    pub fn init(self: *Link, options: *const Options) void {
        self.* = .{ .options = options.*, .database = .{ .log = .{ .slot = .{ .name = "search", .confirmed = 1 }, .publication = "items" } } };
        const items_len = connection.TableLink.columns_len(tables[0]);
        self.links = .{
            .{ .table = tables[0], .columns = self.places[0..items_len] },
            .{ .table = tables[1], .columns = self.places[items_len..] },
        };
        self.replication = .init(&.{ .slot = "search", .publication = "items", .after = options.after, .accepts_unlimited_log = options.accepts_unlimited_log, .purpose = if (options.takes_any_table) .any_table else .{ .listed_tables = &self.links } });
        if (options.takes_any_table) self.program.described = .{};
    }

    /// Runs sessions until the program has each transaction, and the server receives it. Stops when the replication ends.
    pub fn run(self: *Link) !void {
        for (0..self.options.early) |_| self.commit_next();
        for (0..limits.sessions_max) |_| {
            try self.start_session();
            if (try self.run_session()) return self.send_terminate();
            self.server.end_session();
            if (self.replication.refusal != null) return;
            if (self.sessions == 1) if (self.options.between) |change| change(&self.database.log);
        }
        return error.TooManySessions;
    }

    pub fn start_session(self: *Link) !void {
        self.sessions += 1;
        self.has_changes = false;
        self.closed = null;
        self.closed_by = null;
        self.server.init(&.{}, &self.database, .{ .process_id = @intCast(self.sessions), .interruption = self.options.interruption });
        if (self.sessions > 1) {
            self.options.to_server = .{};
            self.options.to_client = .{};
            self.options.changed_at = null;
        }
        self.connection = .init(&.{ .input = &self.input, .output = &self.output, .statements = &.{}, .replication = &self.replication });
        try self.connection.open(&.{ .security = .cleartext, .login = .trust, .user = "app", .replicates = true, .needed_settings = self.replication.needed_settings() });
    }

    /// True says that the program has all, and false that the session has ended.
    pub fn run_session(self: *Link) !bool {
        for (0..limits.rounds_max) |_| {
            const has_moved = self.move();
            if (self.sessions == 1 and self.options.lose_after == self.program.stored_count) self.connection.end_of_stream();
            const has_event = try self.take_events();
            if (self.closed != null) return false;
            if (has_moved or has_event) continue;
            if (self.go_on()) continue;
            return if (self.has_all()) true else error.Stuck;
        }
        return error.TooManyRounds;
    }

    /// Moves bytes until the program has a change, and leaves it there. False says that none came.
    pub fn take_first_change(self: *Link) !bool {
        for (0..limits.rounds_max) |_| {
            const has_moved = self.move();
            const event = self.connection.next() orelse {
                if (!has_moved and !self.go_on()) return false;
                continue;
            };
            if (event.* == .change) return true;
        }
        return false;
    }

    /// Gives the server what the client wrote, and takes nothing from it.
    pub fn move_status(self: *Link) void {
        const bytes = self.connection.send_buffer();
        self.server.receive(bytes, 0);
        self.connection.sent(bytes.len);
    }

    /// Gives each side what the other one wrote. False says that neither wrote anything.
    pub fn move(self: *Link) bool {
        const to_server = self.options.to_server.next(self.connection.send_buffer());
        if (to_server.len > 0) {
            self.server.receive(to_server, 0);
            self.connection.sent(to_server.len);
        }
        if (self.options.to_server.is_at_end()) self.server.end_of_input(0);
        const free = self.connection.receive_buffer();
        const waiting = free[0..@min(self.server.flushed_len, free.len)];
        const start = self.options.to_client.delivered;
        const to_client = self.server.take_output(free[0..self.options.to_client.next(waiting).len]);
        if (self.options.changed_at) |at| if (at >= start and at < start + to_client.len) {
            free[at - start] ^= self.options.changed_with;
        };
        if (to_client.len > 0) self.connection.received(to_client.len);
        const is_server_gone = self.server.phase == .ended and self.server.flushed_len == 0;
        if (is_server_gone or self.options.to_client.is_at_end()) self.connection.end_of_stream();
        return to_server.len > 0 or to_client.len > 0;
    }

    fn take_events(self: *Link) !bool {
        for (0..limits.rounds_max) |taken| {
            const event = self.connection.next() orelse return taken > 0;
            switch (event.*) {
                .started => {},
                .replicating => {
                    try fixtures.expect(!self.has_changes);
                    self.has_changes = true;
                    self.program.start_session();
                },
                .change => |change| {
                    try fixtures.expect(self.has_changes);
                    // The change lies in the input, so nothing may arrive while the program reads it.
                    try fixtures.expect(self.connection.receive_buffer().len == 0);
                    const position = try self.program.take(change) orelse continue;
                    if (!self.options.confirms) continue;
                    try fixtures.expect(self.replication.confirm(position));
                    self.connection.send_status(false);
                },
                .closed => |closed| {
                    self.closed = closed.cause;
                    self.closed_by = if (closed.server) |server| server.sqlstate else null;
                },
                else => return error.UnexpectedEvent,
            }
        }
        unreachable;
    }

    /// Nothing moves. The server sends what is new, another transaction commits, or the client says how far it is.
    fn go_on(self: *Link) bool {
        if (self.server.deadline() != null) {
            self.server.turn(0);
            return true;
        }
        if (self.committed < fixtures.transactions.len) {
            self.commit_next();
            return true;
        }
        if (self.has_all() or self.server.phase != .streaming or self.server.stream.statuses > limits.statuses_max) return false;
        self.connection.send_status(true);
        return true;
    }

    pub fn commit_next(self: *Link) void {
        self.database.log.commit(fixtures.transactions[self.committed]);
        self.database.log.grow(quiet_bytes);
        self.committed += 1;
    }

    /// Whether the program has each transaction, and the server knows that it can drop its whole log.
    fn has_all(self: *const Link) bool {
        const is_reported = self.database.log.slot.?.confirmed == self.database.log.end;
        return self.program.stored_count == fixtures.transactions.len and (is_reported or !self.options.confirms);
    }

    pub fn send_terminate(self: *Link) !void {
        self.connection.close(.closed);
        try testing.expectEqual(.closed, (self.connection.next() orelse return error.Stuck).closed.cause);
        const bytes = self.connection.send_buffer();
        self.server.receive(bytes, 0);
        self.connection.sent(bytes.len);
        try testing.expect(self.server.has_terminate and self.database.log.slot.?.owner == null);
    }

    /// Fails unless the program has what the log has, each transaction once, and the server kept what the program lacked.
    pub fn check(self: *const Link) !void {
        try testing.expectEqual(null, self.server.violation);
        try testing.expectEqual(null, self.replication.refusal);
        try testing.expectEqualDeep(fixtures.Copy.after(self.program.stored_count).*, self.program.stored);
        const confirmed = self.database.log.slot.?.confirmed;
        const next = self.program.stored_count;
        if (next < self.committed) try testing.expect(confirmed <= self.database.log.transactions[next].commit);
    }
};
