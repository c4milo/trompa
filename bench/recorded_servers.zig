//! The servers of a benchmark. The first round of a case runs against the simulated server, and each later round
//! reads what that server sent. So a round holds the work of the pool and no other.
//!
//! This works because the same bytes, times and entropy give the same output (CLAUDE.md, non-negotiable 3), and
//! because a round starts from the state that the one before it left.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim");
const limits = @import("limits.zig");
const Session = sim.Session;

/// The time never moves, so no deadline passes.
pub const now_ns: u64 = 1;

pub const Servers = struct {
    /// One for each connection.
    sessions: [limits.connections_max]Session,
    database: sim.Database,
    mode: enum { live, record, replay },
    /// The bytes that the pool sent in this round, and the reads that it has had.
    sent: usize,
    reads: usize,

    recorded: [limits.recording_bytes_max]u8,
    recorded_len: usize,
    recorded_reads: [limits.reads_max]Read,
    recorded_reads_count: usize,

    /// `sent` counts what the pool had sent before the server said this.
    const Read = struct { end: usize, sent: usize };

    /// Starts each server.
    pub fn start(self: *Servers, answers: []const sim.Answer, options: sim.server.Options, tls: ?*const sim.session.Tls) void {
        self.database = .{};
        self.recorded_len = 0;
        self.mode = .live;
        for (&self.sessions) |*session| session.init(answers, &self.database, options, tls) catch unreachable;
    }

    /// Keeps what the servers say from now on.
    pub fn record(self: *Servers) void {
        self.recorded_len = 0;
        self.recorded_reads_count = 0;
        self.start_round();
        self.mode = .record;
    }

    /// The recording answers from now on.
    pub fn replay(self: *Servers) void {
        assert(self.mode == .record and self.recorded_reads_count > 0);
        self.mode = .replay;
    }

    pub fn start_round(self: *Servers) void {
        self.sent = 0;
        self.reads = 0;
    }

    pub fn receive(self: *Servers, connection: usize, bytes: []const u8) void {
        self.sent += bytes.len;
        if (self.mode != .replay) self.sessions[connection].receive(bytes, now_ns) catch unreachable;
    }

    /// What the server of a connection sends next, `space` bytes at most, or null.
    pub fn next_bytes(self: *Servers, connection: usize, size: usize) ?[]const u8 {
        if (self.mode == .replay) return self.next_recorded(connection);
        const session = &self.sessions[connection];
        if (!session.has_output()) return null;
        const buffer = self.recorded[self.recorded_len..];
        const count = session.take_output(buffer[0..@min(size, buffer.len)]);
        if (self.mode == .record) self.keep(connection, count);
        return buffer[0..count];
    }

    /// The bytes behind the last read are one more read.
    fn keep(self: *Servers, connection: usize, count: usize) void {
        assert(connection == 0);
        self.recorded_len += count;
        self.recorded_reads[self.recorded_reads_count] = .{ .end = self.recorded_len, .sent = self.sent };
        self.recorded_reads_count += 1;
    }

    /// Only the first connection works in a round, because the pool takes the first one that is idle.
    fn next_recorded(self: *Servers, connection: usize) ?[]const u8 {
        if (connection != 0 or self.reads == self.recorded_reads_count) return null;
        const read = self.recorded_reads[self.reads];
        if (self.sent < read.sent) return null;
        const start_index = if (self.reads == 0) 0 else self.recorded_reads[self.reads - 1].end;
        self.reads += 1;
        return self.recorded[start_index..read.end];
    }
};
