//! How a pool takes requests and transactions from the program (docs/design.md §4 and §9).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const value = @import("value");
const event = @import("event.zig");
const nested = @import("pool_nested.zig");
const request_slot = @import("request_slot.zig");
const stop = @import("pool_stop.zig");
const Handle = event.Handle;
const Index = request_slot.Index;
const RequestOptions = event.RequestOptions;
const RequestSlot = request_slot.RequestSlot;
const State = @import("pool_state.zig").State;
const SubmitError = event.SubmitError;
const Transaction = event.Transaction;

/// A slot that the caller fills. `add` or `add_in` gives it to the pool, and `drop` gives it back.
pub fn claim(state: *State, now_ns: u64) SubmitError!*RequestSlot {
    state.see(now_ns);
    if (state.is_closing) return error.Closed;
    const index = state.unused.first orelse return error.QueueFull;
    return &state.memory.requests[index];
}

/// Takes the slot out of those that no request uses.
pub fn use(state: *State, slot: *RequestSlot, options: *const RequestOptions) Index {
    const index = RequestSlot.index_of(slot.id);
    state.unused.remove(state.memory.requests, index);
    slot.token = options.token;
    slot.deadline_ns = options.deadline_ns;
    slot.flow = options.flow;
    slot.span.submitted_ns = state.now.monotonic_ns;
    state.deadline_ns = @min(state.deadline_ns, options.deadline_ns);
    return index;
}

/// Puts the request into the queue. The slot has its request.
pub fn add(state: *State, slot: *RequestSlot, options: *const RequestOptions) SubmitError!Handle {
    slot.request.check();
    try check_position(state, options.after);
    const index = use(state, slot, options);
    slot.phase = .queued;
    set_server(slot, options.server, options.after);
    slot.wants_position = options.wants_position;
    state.queue_of(slot.server).push(state.memory.requests, index);
    return @enumFromInt(slot.id);
}

/// The primary has each change that a program knows of. A pool that takes any server does not know which one that is.
fn check_position(state: *const State, after: ?core.Position) error{PositionNeedsPrimary}!void {
    if (after != null and state.config.require == .any) return error.PositionNeedsPrimary;
}

fn set_server(slot: *RequestSlot, server: event.ServerRole, after: ?core.Position) void {
    slot.server = server;
    slot.after = if (server == .replica) after else null;
}

/// The slot of a transaction that the program has not ended.
pub fn find_open(state: *State, transaction: Transaction) error{TransactionEnded}!*RequestSlot {
    const slot = state.find(@intFromEnum(transaction)) orelse return error.TransactionEnded;
    return if (slot.phase == .open) slot else error.TransactionEnded;
}

/// The same, for a transaction that has none inside. The program gives statements to the innermost one alone.
pub fn find_innermost(state: *State, transaction: Transaction) event.CommitError!*RequestSlot {
    const slot = try find_open(state, transaction);
    return if (slot.transaction.child == null) slot else error.NestedTransactionOpen;
}

/// Puts a statement behind those of its transaction.
pub fn add_in(state: *State, innermost: *RequestSlot, slot: *RequestSlot, options: *const RequestOptions) Handle {
    assert(innermost.phase == .open and slot.request.parts.len == 1);
    const index = use(state, slot, options);
    slot.phase = .queued;
    if (nested.share_loss(state, slot, innermost)) |cause| {
        state.end_request(index, cause, .not_committed);
        return @enumFromInt(slot.id);
    }
    const owner = nested.root_of(state, innermost);
    const owner_index = RequestSlot.index_of(owner.id);
    const transaction = &owner.transaction;
    slot.waits_in = owner_index;
    slot.level = RequestSlot.index_of(innermost.id);
    transaction.waiting.push(state.memory.requests, index);
    if (owner.connection) |connection| {
        _ = state.connections.change(connection);
    } else if (!transaction.is_queued) {
        transaction.is_queued = true;
        state.queue_of(owner.server).push(state.memory.requests, owner_index);
    }
    return @enumFromInt(slot.id);
}

/// Makes the request of a slot, whose parts and parameters are in place.
pub fn set_statements(slot: *RequestSlot, count: usize) void {
    assert(count > 0 and count <= slot.parts.len);
    slot.request = .{ .kind = .statements, .parts = slot.parts[0..count] };
}

/// Copies SQL that is known only at run time, with its values.
pub fn set_dynamic(slot: *RequestSlot, sql: []const u8, values: []const value.Value) SubmitError!void {
    if (value.controls_transaction(sql)) return error.TransactionControl;
    if (values.len > value.limits.parameters_max) return error.TooManyParameters;
    const type_bytes = values.len * @sizeOf(u32);
    if (type_bytes > slot.memory.len) return error.RequestTooLarge;
    const type_ids = std.mem.bytesAsSlice(u32, slot.memory[0..type_bytes]);
    for (type_ids, values) |*type_id, *item| type_id.* = @intFromEnum(item.type_id());
    var writer: core.Writer = .init(slot.memory[type_bytes..]);
    const text = try copy_sql(&writer, sql);
    const start = writer.index;
    for (values) |*item| item.write(&writer) catch |err| return submit_error(err);
    slot.parts[0] = .{
        .statement = .{ .dynamic = .{ .sql = text, .type_ids = type_ids } },
        .parameters = .{ .count = @intCast(values.len), .bytes = writer.written()[start..] },
    };
    set_statements(slot, 1);
}

/// Makes the request of a COPY, whose SQL and check the program has for as long as it runs.
pub fn set_load(slot: *RequestSlot, sql: []const u8, check: *const value.Description) void {
    slot.parts[0] = .{ .statement = .{ .copy = .{ .sql = sql, .check = check } } };
    set_statements(slot, 1);
}

/// Copies the SQL of a COPY that is known only at run time.
pub fn set_copy(slot: *RequestSlot, sql: []const u8) SubmitError!void {
    if (!value.starts_with_command(sql, "COPY")) return error.NotCopy;
    var writer: core.Writer = .init(slot.memory);
    slot.parts[0] = .{ .statement = .{ .copy = .{ .sql = try copy_sql(&writer, sql) } } };
    set_statements(slot, 1);
}

/// Puts a COPY into the queue, or behind the statements of its transaction. The slot has its request.
pub fn add_copy(state: *State, slot: *RequestSlot, options: *const event.CopyOptions) SubmitError!Handle {
    if (options.transaction == .none) return add(state, slot, &options.request());
    return add_in(state, try find_innermost(state, options.transaction), slot, &options.request());
}

pub fn set_script(slot: *RequestSlot, sql: []const u8) SubmitError!void {
    var writer: core.Writer = .init(slot.memory);
    slot.request = .{ .kind = .script, .script = try copy_sql(&writer, sql) };
}

fn copy_sql(writer: *core.Writer, sql: []const u8) SubmitError![]const u8 {
    if (std.mem.indexOfScalar(u8, sql, 0) != null) return error.ZeroByteInText;
    const start = writer.index;
    writer.put(sql) catch return error.RequestTooLarge;
    return writer.written()[start..];
}

pub fn submit_error(err: value.WriteError) SubmitError {
    return switch (err) {
        error.NoSpaceLeft => error.RequestTooLarge,
        else => |other| other,
    };
}

/// Reserves the slot of a transaction, which is also the one of its end. The server learns of it with the first
/// statement.
pub fn begin(state: *State, options: *const event.BeginOptions, now_ns: u64) SubmitError!Transaction {
    const slot = try claim(state, now_ns);
    try check_position(state, options.after);
    var writer: core.Writer = .init(slot.memory);
    options.write(&writer) catch return error.RequestTooLarge;
    slot.transaction = .{ .begin = writer.written(), .is_read_only = options.only_reads() };
    set_server(slot, options.server, options.after);
    _ = use(state, slot, &.{ .deadline_ns = options.deadline_ns });
    slot.phase = .open;
    return @enumFromInt(slot.id);
}

pub const TransactionEnd = enum { commit, rollback };

/// Commits the transaction. The end goes out behind the statements that the program gave before.
pub fn commit(state: *State, id: Transaction, options: *const RequestOptions, now_ns: u64) event.CommitError!Handle {
    state.see(now_ns);
    return end(state, try find_innermost(state, id), .commit, options);
}

/// The same with a rollback, which ends the statements that no connection has, and the transactions inside.
pub fn rollback(state: *State, id: Transaction, options: *const RequestOptions, now_ns: u64) error{TransactionEnded}!Handle {
    state.see(now_ns);
    return end(state, try find_open(state, id), .rollback, options);
}

fn end(state: *State, slot: *RequestSlot, kind: TransactionEnd, options: *const RequestOptions) Handle {
    const handle: Handle = @enumFromInt(slot.id);
    const index = RequestSlot.index_of(slot.id);
    slot.token = options.token;
    slot.deadline_ns = options.deadline_ns;
    slot.phase = .ending;
    slot.span.submitted_ns = state.now.monotonic_ns;
    if (kind == .rollback) {
        stop.end_waiting(state, slot, .transaction_aborted);
        nested.drop_open(state, slot);
    }
    if (slot.is_nested()) {
        nested.end(state, slot, kind);
        return handle;
    }
    slot.request = .{ .kind = if (kind == .commit) .commit else .rollback, .is_in_transaction = true };
    slot.wants_position = options.wants_position and kind == .commit;
    const transaction = &slot.transaction;
    if (transaction.loss) |cause| {
        state.end_request(index, if (kind == .commit) cause else null, .not_committed);
    } else if (is_unsent(slot)) {
        end_unsent(state, slot);
    } else {
        state.deadline_ns = @min(state.deadline_ns, slot.deadline_ns);
        if (slot.connection) |connection| _ = state.connections.change(connection);
    }
    return handle;
}

/// Whether the server has received nothing of a transaction, and will learn nothing. It can have a connection all the same: its
/// statements can end after a replica said its position, and before they go out.
pub fn is_unsent(slot: *const RequestSlot) bool {
    if (!slot.transaction.waiting.is_empty() or slot.transaction.is_begun) return false;
    // The end of a position that is on its way ends the transaction.
    return slot.connection == null or slot.after == null;
}

/// Ends a transaction that the server never learned of. Nothing can be wrong but a statement that did not run.
pub fn end_unsent(state: *State, slot: *RequestSlot) void {
    const index = RequestSlot.index_of(slot.id);
    if (slot.connection) |connection| state.connections.change(connection).transaction = null;
    slot.connection = null;
    if (slot.transaction.is_queued) stop.leave_queue(state, slot);
    if (slot.request.kind == .rollback) return state.end_request(index, null, .not_committed);
    if (slot.transaction.is_spoiled) return state.end_request(index, .transaction_aborted, .not_committed);
    state.end_request(index, null, .committed);
}

/// A rollback whose end the program does not receive.
pub fn abandon(state: *State, id: Transaction, now_ns: u64) void {
    state.see(now_ns);
    const slot = find_open(state, id) catch return;
    slot.transaction.is_silent = true;
    _ = end(state, slot, .rollback, &.{ .deadline_ns = slot.deadline_ns });
}

/// Ends a request early. False when it has ended.
pub fn cancel(state: *State, handle: Handle, now_ns: u64) bool {
    state.see(now_ns);
    const slot = state.find(@intFromEnum(handle)) orelse return false;
    if (slot.phase == .open) return false;
    stop.stop_request(state, RequestSlot.index_of(slot.id), .canceled);
    return true;
}

/// Lets the pool read the next rows of a request with a manual flow, or give the next event of a COPY. False when the
/// request has ended.
pub fn more(state: *State, handle: Handle) bool {
    const slot = state.find(@intFromEnum(handle)) orelse return false;
    if (slot.phase != .sent) return slot.phase == .queued or slot.phase == .listening or slot.phase == .replicating;
    const index = RequestSlot.index_of(slot.id);
    const connection = state.connections.change(slot.connection.?);
    if (connection.paused_by == index) connection.paused_by = null;
    if (slot.request.copy() != null) connection.connection.copy_writer.internal.go_on();
    const stash = connection.stash orelse return true;
    if (stash.request == index) connection.wants_more = true;
    return true;
}
