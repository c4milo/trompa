//! One session of a simulated server, behind TLS or not. It can outlive the connection to it.
const std = @import("std");
const script_module = @import("script.zig");
const server_module = @import("server.zig");
const stdx = @import("stdx");
const tls_server = @import("tls_server.zig");

pub const never: u64 = std.math.maxInt(u64);

pub const Tls = struct { crypto: stdx.crypto.Context, options: tls_server.Options };

pub const Session = struct {
    server: server_module.Server = undefined,
    tls_server: tls_server.TlsServer = undefined,
    is_used: bool = false,
    has_tls: bool = false,
    process_id: u32 = 0,
    /// Whether the server is gone and said nothing. A cancel that it got can still act.
    is_reset: bool = false,
    /// Whether this session brought a cancel, and when the server acts on it.
    has_cancel: bool = false,
    cancel_at_ns: u64 = never,

    /// Starts where it lies, and does not move after this.
    pub fn init(self: *Session, script: []const script_module.Answer, database: *script_module.Database, options: server_module.Options, tls: ?*const Tls) !void {
        self.server.init(script, database, options);
        self.is_used = true;
        self.has_tls = tls != null;
        self.process_id = options.process_id;
        self.is_reset = false;
        self.has_cancel = false;
        self.cancel_at_ns = never;
        if (tls) |found| try self.tls_server.init(&self.server, found.crypto, &found.options);
    }

    pub fn receive(self: *Session, bytes: []const u8, now_ns: u64) !void {
        if (self.server.phase == .ended) return;
        if (self.has_tls) return self.tls_server.receive(bytes, now_ns);
        self.server.receive(bytes, now_ns);
    }

    /// Runs what the time ends.
    pub fn turn(self: *Session, now_ns: u64) void {
        self.server.turn(now_ns);
        self.flush();
    }

    pub fn deadline(self: *const Session) u64 {
        return @min(self.cancel_at_ns, self.server.deadline() orelse never);
    }

    pub fn cancel(self: *Session, now_ns: u64) void {
        self.server.cancel(now_ns);
        self.flush();
    }

    /// The server is gone at once.
    pub fn crash(self: *Session) void {
        self.server.end_session();
        self.is_reset = true;
        if (self.has_tls) self.tls_server.phase = .ended;
    }

    pub fn end_of_input(self: *Session, now_ns: u64) void {
        self.server.end_of_input(now_ns);
    }

    fn flush(self: *Session) void {
        if (self.has_tls) self.tls_server.flush();
    }

    pub fn has_output(self: *const Session) bool {
        return if (self.has_tls) self.tls_server.output_len > 0 else self.server.flushed_len > 0;
    }

    /// Whether the client reads the end of the stream next. The server ends the stream of a cancel after it has acted.
    pub fn has_ended(self: *const Session) bool {
        return self.server.phase == .ended and self.cancel_at_ns == never and !self.has_output();
    }

    pub fn take_output(self: *Session, buffer: []u8) usize {
        return if (self.has_tls) self.tls_server.take_output(buffer).len else self.server.take_output(buffer).len;
    }
};
