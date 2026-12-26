//! A simulated PostgreSQL server on a TCP socket of the loopback, or on a Unix socket.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const sim = @import("sim");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

const Kind = enum(u8) { accept, receive, send, close };

pub const Options = struct {
    script: []const sim.Answer,
    session: sim.server.Options = .{},
    /// Null for a server that takes no TLS.
    tls: ?sim.session.Tls = null,
    /// The database of the primary, for a server that is its replica. Null for a server with a database of its own.
    database: ?*sim.Database = null,
    /// A port of 0 is one that the kernel chooses.
    address: rotor.Address = .ipv4(constants.loopback_ipv4, 0),
    /// The path of a Unix socket, which then stands for the address. The test removes the file after the server stops.
    unix_path: ?[]const u8 = null,
    /// The high half of the `user_data` of its operations. Two servers on one loop have two.
    tag: u32 = constants.server_tag,
};

/// One connection, as the server has it.
const Peer = struct {
    session: sim.Session = undefined,
    descriptor: ?rotor.Descriptor = null,
    input: [limits.chunk_bytes_max]u8 = undefined,
    output: [limits.chunk_bytes_max]u8 = undefined,
    /// The part of the output that the socket has not taken.
    rest: []const u8 = &.{},
    is_receiving: bool = false,
    is_sending: bool = false,
    is_closing: bool = false,
    /// Whether the client ended its stream.
    has_end: bool = false,
};

pub const Server = struct {
    loop: *rotor.Loop,
    options: Options,
    listener: rotor.Descriptor,
    port: u16,
    database: sim.Database,
    peers: [limits.peers_max]Peer,
    /// The connections that it took, and those that ended with a message of the client.
    connections: u32,
    terminate_count: usize,
    is_stopping: bool,
    /// The operations in the loop.
    in_flight: usize,

    /// The server does not move after this.
    pub fn init(self: *Server, loop: *rotor.Loop, options: Options) !void {
        self.loop = loop;
        self.options = options;
        self.listener = try listen(&options);
        errdefer rotor.sync.close_now(self.listener);
        self.port = if (options.unix_path == null) (try rotor.sync.local_address(self.listener)).port else 0;
        self.database = .{};
        for (&self.peers) |*peer| peer.descriptor = null;
        self.connections = 0;
        self.terminate_count = 0;
        self.is_stopping = false;
        self.in_flight = 0;
        try self.submit(.accept_multishot(self.user_data(.accept, 0), self.listener));
    }

    fn listen(options: *const Options) !rotor.Descriptor {
        const path = options.unix_path orelse return rotor.sync.listen(&options.address, .{ .backlog = limits.backlog_max, .reuse_port = false });
        return rotor.sync.listen_unix(&try .init(path), .{ .backlog = limits.backlog_max });
    }

    /// Ends each connection, and takes no more. The loop has work until `has_stopped`.
    pub fn stop(self: *Server) !void {
        assert(!self.is_stopping);
        self.is_stopping = true;
        try self.submit(.close(self.user_data(.close, limits.peers_max), self.listener));
        try self.crash();
    }

    pub fn has_stopped(self: *const Server) bool {
        return self.is_stopping and self.in_flight == 0;
    }

    /// Each session ends at once, and the client learns that the stream ended.
    pub fn crash(self: *Server) !void {
        for (&self.peers, 0..) |*peer, index| {
            if (peer.descriptor == null or peer.is_closing) continue;
            peer.session.crash();
            try self.close(@intCast(index));
        }
    }

    fn user_data(self: *const Server, kind: Kind, index: usize) u64 {
        return @as(u64, self.options.tag) << constants.tag_shift | @as(u64, @intFromEnum(kind)) << constants.kind_shift | index;
    }

    fn submit(self: *Server, operation: rotor.Operation) !void {
        if (self.loop.submit(&.{operation}, &.{}) != 1) return error.LoopFull;
        self.in_flight += 1;
    }

    /// Takes one event of the loop. False when it is not of this server.
    pub fn apply(self: *Server, event: rotor.Event, now_ns: u64) !bool {
        if (event.user_data >> constants.tag_shift != self.options.tag) return false;
        if (event.is_final()) self.in_flight -= 1;
        const kind: Kind = @enumFromInt(@as(u8, @truncate(event.user_data >> constants.kind_shift)));
        const index: u8 = @truncate(event.user_data);
        const count: ?u32 = event.outcome() catch null;
        switch (kind) {
            .accept => {
                if (count) |descriptor| try self.accept(@intCast(descriptor));
                if (event.is_final() and !self.is_stopping) return error.ListenerEnded;
            },
            .receive => try self.receive(index, count orelse 0, now_ns),
            .send => {
                const peer = &self.peers[index];
                peer.is_sending = false;
                peer.rest = if (count) |sent| peer.rest[sent..] else &.{};
            },
            .close => if (index < limits.peers_max) {
                self.peers[index].descriptor = null;
            },
        }
        return true;
    }

    fn accept(self: *Server, descriptor: rotor.Descriptor) !void {
        const index = for (&self.peers, 0..) |*peer, index| {
            if (peer.descriptor == null) break index;
        } else return error.TooManyPeers;
        const peer = &self.peers[index];
        peer.* = .{ .descriptor = descriptor };
        self.connections += 1;
        var session_options = self.options.session;
        session_options.process_id = self.connections;
        try peer.session.init(self.options.script, self.options.database orelse &self.database, session_options, if (self.options.tls) |*tls| tls else null);
    }

    fn receive(self: *Server, index: u8, count: u32, now_ns: u64) !void {
        const peer = &self.peers[index];
        peer.is_receiving = false;
        if (peer.is_closing) return;
        if (count == 0) {
            peer.has_end = true;
            return peer.session.end_of_input(now_ns);
        }
        try peer.session.receive(peer.input[0..count], now_ns);
        if (peer.session.server.violation) |violation| {
            std.debug.print("the server says: {s}\n", .{violation});
            return error.Violation;
        }
        const process_id = peer.session.server.cancel_request orelse return;
        if (peer.session.has_cancel) return;
        peer.session.has_cancel = true;
        for (&self.peers) |*target| {
            if (target.descriptor != null and target.session.process_id == process_id) target.session.cancel(now_ns);
        }
    }

    /// Starts what each connection needs, and runs what the time ends.
    pub fn drive(self: *Server, now_ns: u64) !void {
        for (&self.peers, 0..) |*peer, index| {
            const descriptor = peer.descriptor orelse continue;
            if (peer.is_closing) continue;
            if (peer.session.deadline() <= now_ns) peer.session.turn(now_ns);
            try self.move(peer, descriptor, @intCast(index));
        }
    }

    fn move(self: *Server, peer: *Peer, descriptor: rotor.Descriptor, index: u8) !void {
        if (!peer.is_sending and peer.rest.len == 0) peer.rest = peer.output[0..peer.session.take_output(&peer.output)];
        if (!peer.is_sending and peer.rest.len > 0) {
            peer.is_sending = true;
            try self.submit(.send(self.user_data(.send, index), descriptor, peer.rest));
        }
        if (!peer.is_receiving and !peer.has_end) {
            peer.is_receiving = true;
            try self.submit(.receive(self.user_data(.receive, index), descriptor, &peer.input));
        }
        if (!peer.is_sending and peer.session.has_ended()) try self.close(index);
    }

    fn close(self: *Server, index: u8) !void {
        const peer = &self.peers[index];
        assert(!peer.is_closing);
        peer.is_closing = true;
        self.terminate_count += @intFromBool(peer.session.server.has_terminate);
        try self.submit(.close(self.user_data(.close, index), peer.descriptor.?));
    }

    /// The time when a session ends a wait, or `sim.session.never`.
    pub fn deadline(self: *const Server) u64 {
        var least = sim.session.never;
        for (&self.peers) |*peer| {
            if (peer.descriptor != null and !peer.is_closing) least = @min(least, peer.session.deadline());
        }
        return least;
    }
};
