//! A network and its servers, in memory and on a virtual clock. It runs each operation that a pool asks for, and it
//! can delay, split, lose and end what goes over it.
const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const pool_module = @import("pool");
const sim = @import("sim");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const Draw = @import("draw.zig").Draw;
const Now = pool_module.Now;
const Operation = pool_module.Operation;
const Result = pool_module.Result;
const Session = sim.Session;
const never = sim.session.never;

/// One server of the network, which more than one session can reach.
pub const Host = struct {
    kind: enum {
        up,
        /// It refuses each connection.
        down,
        /// It never answers.
        silent,
        /// It takes the connection, and then it says nothing.
        mute,
    } = .up,
    options: sim.server.Options = .{},
    /// How far it has applied the log, while it is a standby. A new one has all of it.
    applied: u64 = std.math.maxInt(u64),
    /// The connections that the pool tried, and those that the server took.
    attempts: usize = 0,
    connections: usize = 0,
};

pub const Faults = struct {
    /// How often a new connection is refused or gets no answer, a session crashes, and a stream goes silent: once
    /// in so many times, or never for zero.
    connect: usize = 0,
    crash: usize = 0,
    stall: usize = 0,
    /// Whether an operation takes a random time, and a stream moves in random pieces.
    is_random: bool = false,
    /// The longest time before a server acts on a cancel.
    cancel_ns_max: u64 = 1,
};

/// One connection of the pool, as the network sees it.
const Socket = struct {
    session: ?usize = null,
    /// Nothing arrives any more, in each direction, and nobody learns of it.
    is_silent: bool = false,
    /// The socket takes no more bytes, so a send does not end.
    is_full: bool = false,
    opening: ?struct { is_resolve: bool, is_unix: bool = false, at_ns: u64, host: ?usize } = null,
    receive: ?struct { buffer: []u8, at_ns: u64 = never } = null,
    send: ?struct { bytes: []const u8, arrives_at_ns: u64, at_ns: u64, has_arrived: bool = false } = null,
    close_at_ns: u64 = never,

    fn next_time(self: *const Socket) u64 {
        var least = self.close_at_ns;
        if (self.opening) |*opening| least = @min(least, opening.at_ns);
        if (self.receive) |*receive| least = @min(least, if (self.is_silent) never else receive.at_ns);
        if (self.send) |*send| least = @min(least, if (send.has_arrived) send.at_ns else send.arrives_at_ns);
        return least;
    }
};

/// The pool that the network serves, whatever its sizes are.
pub const Client = struct {
    pool: *anyopaque,
    turn: *const fn (*anyopaque, Now, []Operation) usize,
    complete: *const fn (*anyopaque, pool_module.OperationId, *const Result, Now) void,
    deadline: *const fn (*anyopaque) ?u64,

    pub fn of(comptime Pool: type, pool: *Pool) Client {
        const calls = struct {
            fn turn(pointer: *anyopaque, now: Now, operations: []Operation) usize {
                return cast(pointer).turn(now, operations);
            }
            fn complete(pointer: *anyopaque, id: pool_module.OperationId, result: *const Result, now: Now) void {
                cast(pointer).complete(id, result, now);
            }
            fn deadline(pointer: *anyopaque) ?u64 {
                return cast(pointer).deadline();
            }
            fn cast(pointer: *anyopaque) *Pool {
                return @ptrCast(@alignCast(pointer));
            }
        };
        return .{ .pool = pool, .turn = calls.turn, .complete = calls.complete, .deadline = calls.deadline };
    }
};

pub const Network = struct {
    client: Client,
    script: []const sim.Answer,
    database: sim.Database = .{},
    hosts: [limits.servers_max]Host = @splat(.{}),
    /// The addresses of each name, by their hosts. A name leads to its own host alone when this is empty.
    addresses: []const u8 = &.{},
    tls: ?sim.session.Tls = null,
    faults: Faults = .{},
    draw: Draw = .init(0),
    now_ns: u64 = 1,
    sockets: [limits.sockets_max]Socket = @splat(.{}),
    sessions: [limits.sessions_max]Session,
    /// The host of each session.
    session_hosts: [limits.sessions_max]usize = undefined,
    last_process_id: u32 = 0,
    /// The operations that started and those that ended, and the times when a server went on.
    steps: usize = 0,
    /// Whether the pool has nothing to do until something ends, the time comes, or the program asks for more.
    is_quiet: bool = false,
    /// The sessions that the pool ended with a message.
    terminate_count: usize = 0,
    /// The cancels that hit a statement or a commit.
    cancels: usize = 0,
    /// What learns of each cancel that hits.
    watcher: ?struct { context: *anyopaque, on_cancel: *const fn (*anyopaque, *const sim.Server, u64) anyerror!void } = null,

    pub fn init(self: *Network, client: Client, script: []const sim.Answer) void {
        const sessions = &self.sessions;
        self.* = .{ .client = client, .script = script, .sessions = undefined };
        for (sessions) |*session| {
            session.is_used = false;
            session.cancel_at_ns = never;
        }
    }

    pub fn now(self: *const Network) Now {
        return .{ .monotonic_ns = self.now_ns, .unix_seconds = sim.certificates.valid_at };
    }

    /// The address that leads to a host.
    pub fn address(host: usize) pool_module.Address {
        var found: pool_module.Address = .{ .family = .ipv4, .bytes = @splat(0) };
        found.bytes[0] = @intCast(host);
        return found;
    }

    /// One round: the pool says what it needs, and then the time moves to the next thing that happens, `until_ns`
    /// at most. Returns false when nothing can happen.
    pub fn step(self: *Network, until_ns: u64) !bool {
        var operations: [limits.operations_max]Operation = undefined;
        const count = self.client.turn(self.client.pool, self.now(), &operations);
        // A driver waits when the pool is quiet, so work that comes now would come late.
        if (self.is_quiet and count > 0) return error.LateWork;
        for (operations[0..count]) |*operation| try self.start(operation);
        self.arm_receives();
        const deadline_ns = self.client.deadline(self.client.pool) orelse never;
        const next_ns = @min(self.next_time(), deadline_ns, until_ns);
        if (next_ns == never) return false;
        self.now_ns = @max(self.now_ns, next_ns);
        const steps = self.steps;
        try self.run();
        self.is_quiet = self.steps == steps and self.now_ns < deadline_ns;
        return true;
    }

    /// Runs what is due, with no turn of the pool before it.
    pub fn run_due(self: *Network) !void {
        self.arm_receives();
        try self.run();
    }

    /// Gives a time to each receive that can end.
    fn arm_receives(self: *Network) void {
        for (&self.sockets) |*socket| {
            const receive = if (socket.receive) |*receive| receive else continue;
            const session = &self.sessions[socket.session.?];
            if (socket.is_silent or receive.at_ns != never) continue;
            if (session.has_output() or session.has_ended() or session.is_reset) receive.at_ns = self.now_ns + self.delay();
        }
    }

    fn delay(self: *Network) u64 {
        return if (self.faults.is_random) self.draw.below(limits.delay_ns_max) else 0;
    }

    fn happens(self: *Network, once_in: usize) bool {
        return once_in > 0 and self.draw.once_in(once_in);
    }

    fn start(self: *Network, operation: *const Operation) !void {
        self.steps += 1;
        const socket = &self.sockets[operation.id.connection];
        const at_ns = self.now_ns + self.delay();
        switch (operation.kind) {
            .resolve => |name| {
                try testing.expect(socket.opening == null and socket.session == null and socket.close_at_ns == never);
                socket.opening = .{ .is_resolve = true, .at_ns = at_ns, .host = host_of_name(name) };
            },
            .connect => |*to| {
                try testing.expect(socket.opening == null and socket.session == null and socket.close_at_ns == never);
                socket.opening = .{ .is_resolve = false, .at_ns = at_ns, .host = to.address.bytes[0] };
            },
            .connect_unix => |*to| {
                try testing.expect(socket.opening == null and socket.session == null and socket.close_at_ns == never);
                socket.opening = .{ .is_resolve = false, .is_unix = true, .at_ns = at_ns, .host = host_of_name(to.directory) };
            },
            .receive => |buffer| {
                try testing.expect(socket.receive == null and socket.session != null and buffer.len > 0 and socket.close_at_ns == never);
                @memset(buffer[0..@min(buffer.len, constants.watched_bytes)], constants.watched_byte);
                socket.receive = .{ .buffer = buffer };
            },
            .send => |bytes| {
                try testing.expect(socket.send == null and socket.session != null and bytes.len > 0 and socket.close_at_ns == never);
                socket.send = .{ .bytes = self.piece(bytes), .arrives_at_ns = at_ns, .at_ns = at_ns + self.delay() };
            },
            .close => {
                try testing.expect(socket.close_at_ns == never);
                socket.close_at_ns = at_ns;
            },
        }
    }

    fn host_of_name(name: []const u8) ?usize {
        const digit = name[name.len - 1];
        return if (std.ascii.isDigit(digit)) digit - '0' else null;
    }

    fn piece(self: *Network, bytes: anytype) @TypeOf(bytes) {
        if (!self.faults.is_random) return bytes;
        return bytes[0 .. 1 + self.draw.below(@min(bytes.len, limits.piece_bytes_max))];
    }

    fn next_time(self: *const Network) u64 {
        var least = never;
        for (&self.sockets) |*socket| least = @min(least, socket.next_time());
        for (&self.sessions) |*session| {
            if (session.is_used) least = @min(least, session.deadline());
        }
        return least;
    }

    /// Runs what is due.
    fn run(self: *Network) !void {
        try self.run_servers();
        for (0..self.sockets.len) |index| {
            try self.run_opening(index);
            try self.run_send(index);
            try self.run_receive(index);
            self.run_close(index);
        }
        for (&self.sessions, 0..) |*session, place| {
            if (session.is_used) try self.check_session(session, place);
        }
    }

    fn run_servers(self: *Network) !void {
        for (&self.sessions) |*session| {
            if (session.is_used and session.deadline() <= self.now_ns) {
                session.turn(self.now_ns);
                self.steps += 1;
            }
            if (session.is_used and session.cancel_at_ns <= self.now_ns) try self.apply_cancel(session);
        }
    }

    /// The client broke no rule. A session that has ended, and that no connection reads, is free again.
    fn check_session(self: *Network, session: *Session, place: usize) !void {
        if (session.server.violation) |violation| {
            std.debug.print("the server says: {s}\n", .{violation});
            return error.Violation;
        }
        try testing.expectEqual(0, session.server.nested_begins);
        for (&self.sockets) |*socket| {
            if (socket.session == place) return;
        }
        if (session.server.phase != .ended or session.cancel_at_ns != never) return;
        session.is_used = false;
        self.terminate_count += @intFromBool(session.server.has_terminate);
    }

    fn complete(self: *Network, index: usize, kind: @FieldType(pool_module.OperationId, "kind"), result: Result) void {
        self.steps += 1;
        self.client.complete(self.client.pool, .{ .connection = @intCast(index), .kind = kind }, &result, self.now());
    }

    fn run_opening(self: *Network, index: usize) !void {
        const socket = &self.sockets[index];
        const opening = socket.opening orelse return;
        if (opening.at_ns > self.now_ns) return;
        const host = opening.host orelse {
            socket.opening = null;
            return self.complete(index, .resolve, .failed);
        };
        if (opening.is_resolve) {
            socket.opening = null;
            return self.resolve(index, host);
        }
        self.hosts[host].attempts += 1;
        const is_faulty = self.happens(self.faults.connect);
        if (self.hosts[host].kind == .silent or (is_faulty and self.draw.flip())) {
            socket.opening.?.at_ns = never;
            return;
        }
        socket.opening = null;
        if (self.hosts[host].kind == .down or is_faulty) return self.complete(index, .connect, .failed);
        // PostgreSQL has no TLS on a Unix socket.
        try self.open_session(index, host, if (opening.is_unix) null else if (self.tls) |*tls| tls else null);
        self.complete(index, .connect, .connected);
    }

    fn resolve(self: *Network, index: usize, host: usize) void {
        var found: [limits.servers_max]pool_module.Address = undefined;
        found[0] = address(host);
        for (self.addresses, found[0..self.addresses.len]) |other, *place| place.* = address(other);
        self.complete(index, .resolve, .{ .resolved = found[0..@max(1, self.addresses.len)] });
    }

    fn open_session(self: *Network, index: usize, host: usize, tls: ?*const sim.session.Tls) !void {
        const place = for (&self.sessions, 0..) |*session, place| {
            if (!session.is_used) break place;
        } else return error.TooManySessions;
        const session = &self.sessions[place];
        self.last_process_id += 1;
        var options = self.hosts[host].options;
        options.process_id = self.last_process_id;
        options.applied = &self.hosts[host].applied;
        self.session_hosts[place] = host;
        try session.init(self.script, &self.database, options, tls);
        self.hosts[host].connections += 1;
        self.sockets[index].session = place;
        self.sockets[index].is_silent = self.hosts[host].kind == .mute;
        self.sockets[index].is_full = false;
    }

    fn run_send(self: *Network, index: usize) !void {
        const socket = &self.sockets[index];
        const send = if (socket.send) |*send| send else return;
        const session = &self.sessions[socket.session.?];
        if (!send.has_arrived and send.arrives_at_ns <= self.now_ns) {
            send.has_arrived = true;
            try self.arrive(socket, session, send.bytes);
        }
        if (socket.is_full) send.at_ns = never;
        if (!send.has_arrived or send.at_ns > self.now_ns) return;
        const count = send.bytes.len;
        socket.send = null;
        // The socket of a server that is gone takes nothing, but what the server sent before can still arrive.
        const is_broken = session.server.phase == .ended and (!self.faults.is_random or self.draw.flip());
        self.complete(index, .send, if (is_broken) .failed else .{ .sent = count });
    }

    /// The bytes come to the server, unless the stream goes silent now.
    fn arrive(self: *Network, socket: *Socket, session: *Session, bytes: []const u8) !void {
        if (self.happens(self.faults.stall)) {
            socket.is_silent = true;
            socket.is_full = self.draw.flip();
        }
        if (!socket.is_silent) try session.receive(bytes, self.now_ns);
        if (self.happens(self.faults.crash)) session.crash();
        if (session.server.cancel_request == null or session.has_cancel) return;
        session.has_cancel = true;
        session.cancel_at_ns = self.now_ns + self.draw.below(self.faults.cancel_ns_max);
    }

    /// The signal of a cancel, which hits whatever the session runs then.
    fn apply_cancel(self: *Network, session: *Session) !void {
        session.cancel_at_ns = never;
        const process_id = session.server.cancel_request.?;
        for (&self.sessions) |*target| {
            if (!target.is_used or target.process_id != process_id) continue;
            if (target.server.work.wait == null and target.server.phase != .copying) return;
            self.cancels += 1;
            if (self.watcher) |*watcher| try watcher.on_cancel(watcher.context, &target.server, self.now_ns);
            return target.cancel(self.now_ns);
        }
    }

    fn run_receive(self: *Network, index: usize) !void {
        const socket = &self.sockets[index];
        const receive = if (socket.receive) |*receive| receive else return;
        const session = &self.sessions[socket.session.?];
        if (socket.is_silent or receive.at_ns > self.now_ns) return;
        // Nobody but the socket writes there until the receive ends.
        const watched = receive.buffer[0..@min(receive.buffer.len, constants.watched_bytes)];
        try testing.expect(std.mem.allEqual(u8, watched, constants.watched_byte));
        const buffer = self.piece(receive.buffer);
        const count = session.take_output(buffer);
        socket.receive = null;
        self.complete(index, .receive, if (count == 0 and session.is_reset) .failed else .{ .received = count });
    }

    /// The server learns of the end after it has read what arrived.
    fn run_close(self: *Network, index: usize) void {
        const socket = &self.sockets[index];
        if (socket.close_at_ns > self.now_ns) return;
        const opening = socket.opening;
        const has_receive = socket.receive != null;
        const has_send = socket.send != null;
        if (socket.session) |place| self.sessions[place].end_of_input(self.now_ns);
        socket.* = .{};
        if (opening) |*ended| self.complete(index, if (ended.is_resolve) .resolve else .connect, .failed);
        if (has_receive) self.complete(index, .receive, .failed);
        if (has_send) self.complete(index, .send, .failed);
        self.complete(index, .close, .closed);
    }

    /// The host becomes the primary, also for the sessions that it has.
    pub fn promote(self: *Network, host: usize) void {
        self.hosts[host].options.is_standby = false;
        for (&self.sessions, &self.session_hosts) |*session, session_host| {
            if (session.is_used and session_host == host) session.server.promote();
        }
    }

    /// The sessions of one host are gone.
    pub fn crash_host(self: *Network, host: usize) void {
        for (&self.sessions, &self.session_hosts) |*session, session_host| if (session.is_used and session_host == host) session.crash();
    }

    pub fn has_session(self: *const Network, host: *const Host) bool {
        for (&self.sessions, self.session_hosts) |*session, place| {
            if (session.is_used and host == &self.hosts[place]) return true;
        }
        return false;
    }

    /// Each server is gone at once, and starts again.
    pub fn crash(self: *Network) void {
        for (&self.sessions) |*session| if (session.is_used) session.crash();
    }

    /// The session that a server gave this number, from one up.
    pub fn session_of(self: *Network, process_id: u32) *Session {
        for (&self.sessions) |*session| if (session.process_id == process_id) return session;
        unreachable;
    }

    /// Runs what the servers have got, after the pool is gone.
    pub fn end_servers(self: *Network) !void {
        for (0..limits.rounds_max) |_| {
            var next_ns = never;
            for (&self.sessions) |*session| {
                if (session.is_used) next_ns = @min(next_ns, session.deadline());
            }
            if (next_ns == never) return;
            self.now_ns = @max(self.now_ns, next_ns);
            try self.run_servers();
        }
        return error.Stuck;
    }
};
