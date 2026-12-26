//! What a connection writes of its requests, and when (docs/design.md §6).
const assert = @import("std").debug.assert;
const core = @import("core");
const value = @import("value");
const wire = @import("wire");
const connection_module = @import("connection.zig");
const connection_replication = @import("connection_replication.zig");
const progress = @import("progress.zig");
const progress_copy = @import("progress_copy.zig");
const Connection = connection_module.Connection;
const Pending = connection_module.Pending;
const Request = @import("request.zig").Request;

/// Takes a request behind those that the connection has, and writes what the output has space for.
pub fn add(self: *Connection, request: *const Request) void {
    const index = self.queue_count;
    self.queue[index] = plan(self, request);
    self.queue_count += 1;
    write(self, index);
}

/// Writes what the output has space for. A request waits here while the one before it is described.
pub fn fill(self: *Connection) void {
    if (self.phase == .ready and self.written_count == self.queue_count and self.copy_refusal == .none) {
        return if (self.replication) |replication| connection_replication.fill(self, replication);
    }
    write(self, null);
}

/// The plan of the request at `planned` was made just now.
fn write(self: *Connection, planned: ?usize) void {
    var writer = self.output.writer() orelse return;
    // What has no space waits for `sent`. An empty output has space for each statement and for a login.
    switch (self.phase) {
        .starting => self.start.write_due(&writer) catch assert(!self.output.is_empty()),
        .ready => write_all(self, &writer, planned) catch assert(!self.output.is_empty() or self.output.place(&writer) > self.output.written),
        .tls_requested, .tls_handshake, .closing, .closed => return,
    }
    self.output.keep(&writer);
}

fn write_all(self: *Connection, writer: *core.Writer, planned: ?usize) core.Writer.Error!void {
    try write_copy_refusal(self, writer);
    for (self.written_count..self.queue_count) |index| {
        const pending = &self.queue[index];
        if (is_unwanted(self, pending) or waits_for_begin(self, index)) return;
        if (!pending.has_started and index != planned) pending.* = plan(self, pending.request);
        pending.has_started = true;
        const is_sync_safe = pending.request.copy() != null and progress_copy.is_sync_safe(&pending.progress);
        try pending.cursor.write(writer, pending.request, self.statements, is_sync_safe);
        if (!pending.cursor.is_whole()) return;
        pending.end_at = self.output.place(writer);
        self.written_count += 1;
    }
}

/// The server drops a Sync that arrives while it waits for the data of a COPY. So a statement whose Sync
/// is out needs another one.
fn write_copy_refusal(self: *Connection, writer: *core.Writer) core.Writer.Error!void {
    if (self.copy_refusal == .none) return;
    const start = writer.index;
    errdefer writer.index = start;
    wire.client.copy_fail(writer, "trompa does not run COPY") catch |err| switch (err) {
        error.NoSpaceLeft => return error.NoSpaceLeft,
        error.ZeroByteInText => unreachable,
    };
    if (self.copy_refusal == .with_sync) try wire.client.sync(writer);
    self.copy_refusal = .none;
}

/// The parts of a request that the server describes, each for its own reason (`progress.zig`).
const Sets = struct {
    unprepared: progress.Parts = .initEmpty(),
    dynamic: progress.Parts = .initEmpty(),
    named: progress.Parts = .initEmpty(),

    fn add_unprepared(self: *Sets, index: usize, statement: *const value.Description) void {
        self.unprepared.set(index);
        self.named.setValue(index, statement.named.len > 0);
    }
};

/// What the server must do for a request. A request that waits behind another one is planned again
/// before it is written, because the other can prepare its statements.
fn plan(self: *const Connection, request: *const Request) Pending {
    var sets: Sets = .{};
    for (request.parts, 0..) |*part, index| switch (part.statement) {
        .declared => |statement| {
            assert(statement < self.statements.len);
            if (!self.prepared.isSet(statement)) sets.add_unprepared(index, &self.statements[statement]);
        },
        .dynamic => sets.dynamic.set(index),
        .copy => |*copy| if (copy.check) |check| sets.named.setValue(index, check.named.len > 0),
    };
    return .{
        .request = request,
        .progress = .init(&.{
            .kind = request.kind,
            .is_in_transaction = request.is_in_transaction,
            .begins = request.begin_count(),
            .is_bundle = request.is_bundle,
            .part_count = @intCast(request.parts.len),
            .unprepared = sets.unprepared,
            .dynamic = sets.dynamic,
            .named = sets.named,
            .copy = if (request.copy()) |copy| if (copy.check == null) .stream else .load else .none,
        }),
        .cursor = .init(request, sets.unprepared, self.is_spoiled and request.kind == .commit),
    };
}

/// Whether the request is a statement that must not run, because one before it did not.
pub fn is_unwanted(self: *const Connection, pending: *const Pending) bool {
    return self.is_spoiled and !pending.has_started and pending.request.kind == .statements and pending.request.is_in_transaction;
}

/// A statement behind a BEGIN that fails would run, and commit by itself.
fn waits_for_begin(self: *const Connection, index: usize) bool {
    return index > 0 and self.queue[index].request.kind == .statements and self.queue[index - 1].request.begin != null;
}
