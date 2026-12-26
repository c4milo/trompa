//! The one replication of a pool, and the connection that it has (docs/design.md §4, "Logical replication"). That connection
//! opens with `replicate` or `make_slot`, and it takes no request. What it says to the server is in `connection.Replication`.
const std = @import("std");
const assert = std.debug.assert;
const connection_module = @import("connection");
const core = @import("core");
const connect = @import("pool_connect.zig");
const connection_slot = @import("connection_slot.zig");
const constants = @import("constants.zig");
const event_module = @import("event.zig");
const pool_log = @import("pool_log.zig");
const request_slot = @import("request_slot.zig");
const stop_module = @import("pool_stop.zig");
const submit = @import("pool_submit.zig");
const work = @import("pool_work.zig");
const ConnectFailure = @import("pool_status.zig").ConnectFailure;
const Index = request_slot.Index;
const Reconnect = @import("reconnect.zig").Reconnect;
const Replication = connection_module.Replication;
const RequestSlot = request_slot.RequestSlot;
const State = @import("pool_state.zig").State;
const never = request_slot.never;

/// What the pool knows of its replication. It lasts from one session to the next.
pub const Replicator = struct {
    /// The request of the last `replicate` or `make_slot`. No other request has this number.
    id: u64 = 0,
    replication: Replication = undefined,
    reconnect: Reconnect,
    /// When the server said something last, or could not because the program had an event.
    last_received_ns: u64 = 0,
    /// Whether the log has the entry for a late replication.
    is_late: bool = false,
};

pub const ReplicationStatus = struct {
    /// Whether the server sends its changes now. If not, the pool opens a new session.
    is_replicating: bool,
    /// The place of the slot: the server knows that the program has each change before it. Zero before the first session.
    confirmed: core.Position,
    /// At least so much log does the server keep for the slot. A transaction that is open for a long time makes it more.
    kept_bytes: u64,
    /// How much the server allows. Null when it sets no limit, and before the first session.
    limit_bytes: ?u64,
    /// The last session that did not start. Null once another one has. Its slices are valid until the next `turn` or `take`.
    last_failure: ?ConnectFailure,
};

/// Gives each table of the program its part of `columns`.
pub fn init_links(comptime tables: []const type, links: *[tables.len]connection_module.TableLink, columns: []u16) void {
    var start: usize = 0;
    inline for (tables, links) |Table, *link| {
        const count = comptime connection_module.TableLink.columns_len(&Table.table);
        link.* = .{ .table = &Table.table, .columns = columns[start..][0..count] };
        start += count;
    }
    assert(start == columns.len);
}

/// Takes a replication from the program. One whose final event the program has makes place for the next.
pub fn replicate(state: *State, options: *const event_module.ReplicateOptions, now_ns: u64) event_module.ReplicateError!event_module.Handle {
    return add(state, now_ns, "START_REPLICATION", &.{ .token = options.token, .deadline_ns = never }, &.{
        .slot = options.slot,
        .publication = options.publication,
        .after = options.after,
        .accepts_unlimited_log = options.accept_unlimited_log,
        // `pool_options.check_replicated` lets no pool have both, or none.
        .purpose = if (state.memory.links.len == 0) .any_table else .{ .listed_tables = state.memory.links },
    });
}

/// Takes a new slot from the program. It has the connection of the replication.
pub fn make_slot(state: *State, options: *const event_module.MakeSlotOptions, now_ns: u64) event_module.ReplicateError!event_module.Handle {
    return add(state, now_ns, "CREATE_REPLICATION_SLOT", &.{ .token = options.token, .deadline_ns = options.deadline_ns }, &.{
        .slot = options.slot,
        .publication = options.publication,
        .accepts_unlimited_log = options.accept_unlimited_log,
        .purpose = .new_slot,
    });
}

/// `command` is what the span of the request says.
fn add(state: *State, now_ns: u64, command: []const u8, request: *const event_module.RequestOptions, options: *const connection_module.ReplicationOptions) event_module.ReplicateError!event_module.Handle {
    state.release_final(state.replicator.id);
    const slot = submit.claim(state, now_ns) catch |err| return switch (err) {
        error.Closed => error.Closed,
        else => error.QueueFull,
    };
    if (!is_slot_name(options.slot)) return error.InvalidSlot;
    if (!is_publication_name(options.publication)) return error.InvalidPublication;
    if (is_in_use(state)) return error.AlreadyReplicating;
    slot.request = .{ .kind = .script, .script = command };
    _ = submit.use(state, slot, request);
    slot.phase = .replicating;
    const replicator = &state.replicator;
    replicator.id = slot.id;
    replicator.is_late = false;
    replicator.replication = .init(options);
    // The endpoint that works for the requests is most likely the one.
    replicator.reconnect.failures = 0;
    replicator.reconnect.endpoint = state.reconnect.endpoint;
    _ = state.connections.change(state.memory.replicator.?);
    return @enumFromInt(slot.id);
}

/// `ReplicationSlotValidateName` in PostgreSQL's slot.c.
fn is_slot_name(name: []const u8) bool {
    if (name.len == 0 or name.len > connection_module.limits.name_bytes_max) return false;
    for (name) |byte| switch (byte) {
        'a'...'z', '0'...'9', '_' => {},
        else => return false,
    };
    return true;
}

fn is_publication_name(name: []const u8) bool {
    if (name.len == 0 or name.len > connection_module.limits.name_bytes_max) return false;
    return std.mem.indexOfScalar(u8, name, 0) == null and std.unicode.utf8ValidateSlice(name);
}

/// The slot of the last request for the replication, until its final event is made.
fn find(state: *const State) ?*RequestSlot {
    const slot = state.find(state.replicator.id) orelse return null;
    assert(slot.phase == .replicating);
    return slot;
}

/// Whether the program has not taken the final event.
fn is_in_use(state: *const State) bool {
    const slot = &state.memory.requests[RequestSlot.index_of(state.replicator.id)];
    return slot.id == state.replicator.id and slot.phase != .free;
}

/// Whether the pool lacks the connection of its replication.
pub fn wants_connection(state: *const State) bool {
    const index = state.memory.replicator orelse return false;
    return state.connections.get(index).is_free() and find(state) != null;
}

pub fn start_connection(state: *State) void {
    if (!wants_connection(state)) return;
    // The end of the pool ends the replication.
    assert(!state.is_closing);
    const reconnect = &state.replicator.reconnect;
    if (state.now.monotonic_ns < reconnect.retry_at_ns) return;
    _ = connect.start_slot(state, state.connections.change(state.memory.replicator.?), reconnect.endpoint, reconnect.round);
}

/// The connection has a session, and it asks for the slot.
pub fn on_started(state: *State, index: u8) void {
    pool_log.on_sent(state, index, find(state).?);
}

/// The server has what the replication needs, and its changes come from now on.
pub fn on_replicating(state: *State, index: u8) void {
    connect.make_ready(state, index);
    const slot = state.connections.change(index);
    slot.own = .replication;
    slot.start_wait(state.now.monotonic_ns, constants.replication_status_ns);
    note_late(state, index);
    work.stash_event(state, index, RequestSlot.index_of(state.replicator.id), .replicating);
}

/// The server has made the slot. The session holds its snapshot and does nothing else until the program ends it.
pub fn on_slot_made(state: *State, index: u8, made: *const connection_module.NewSlot) void {
    connect.make_ready(state, index);
    state.connections.change(index).own = .replication;
    const request = find(state).?;
    request.deadline_ns = never;
    work.stash_event(state, index, RequestSlot.index_of(request.id), .{ .slot_made = .{ .position = made.position, .snapshot = made.snapshot.view() } });
}

/// Whether the server makes the slot now. The deadline of the request ends that wait, and not the one of the start of a session.
pub fn waits_for_slot(state: *const State) bool {
    return find(state) != null and state.replicator.replication.slot_outcome == .unknown;
}

pub fn on_change(state: *State, index: u8, change: *const connection_module.Change) void {
    work.stash_event(state, index, RequestSlot.index_of(state.replicator.id), .{ .change = change });
}

/// Tells the server how far the program is, and asks for an answer. A server that does not give one in time is lost.
pub fn on_status_due(state: *State, index: u8) void {
    const slot = state.connections.change(index);
    const now_ns = state.now.monotonic_ns;
    const replicator = &state.replicator;
    // While the program has an event, the connection reads nothing.
    if (replicator.replication.take_received() or slot.stash != null) replicator.last_received_ns = now_ns;
    if (now_ns -| replicator.last_received_ns >= state.config.replication_timeout_ns) {
        slot.is_probe_lost = true;
        slot.limit_ns = never;
        return slot.close(.deadline, now_ns);
    }
    slot.start_wait(now_ns, constants.replication_status_ns);
    slot.connection.clock_us = clock_us(state);
    slot.connection.send_status(true);
    note_late(state, index);
}

/// Microseconds since 2000, as PostgreSQL counts them.
fn clock_us(state: *const State) i64 {
    const seconds = @as(i64, @intCast(@min(state.now.unix_seconds, std.math.maxInt(u32)))) - constants.unix_seconds_of_2000;
    return seconds * constants.microseconds_per_second;
}

/// Writes to the log when the slot comes close to its limit, and once for each time that it does.
fn note_late(state: *State, index: u8) void {
    const replication = &state.replicator.replication;
    const limit_bytes = replication.limit_bytes orelse return;
    const kept_bytes = replication.kept_bytes();
    const is_late = kept_bytes > limit_bytes / constants.replication_late_divisor;
    if (is_late and !state.replicator.is_late) pool_log.on_replication_late(state, index, kept_bytes, limit_bytes);
    state.replicator.is_late = is_late;
}

/// The program has stored each change up to `position`. The next operations tell the server.
pub fn confirm(state: *State, handle: event_module.Handle, position: core.Position) error{UnknownPosition}!void {
    const slot = state.find(@intFromEnum(handle)) orelse return;
    if (slot.phase != .replicating or !state.replicator.replication.confirm(position)) return error.UnknownPosition;
    const connection = state.connections.change(state.memory.replicator.?);
    if (connection.phase == .open) connection.connection.clock_us = clock_us(state);
}

/// The session is over. The replication goes on with another one, unless the server or the program cannot.
pub fn on_closed(state: *State, index: u8, closed: *const connection_module.Closed) void {
    const request = find(state) orelse return;
    const replication = &state.replicator.replication;
    replication.end_session(closed.cause.of_request(true));
    const refusal = replication.refusal orelse return;
    // A server that refuses the login never learned of the replication.
    if (request.span.sent_ns != null) pool_log.on_answer(state, request);
    work.give_end(state, index, RequestSlot.index_of(request.id), .{ .failed = .{
        .cause = refusal.cause,
        .outcome = replication.slot_outcome,
        .server = closed.server,
        .table = refusal.table,
        .span = &request.span,
    } });
}

/// The program ends the replication, or the pool closes. The session tells the server the last position before it ends.
pub fn stop(state: *State, request: Index, cause: core.Cause) void {
    const slot = &state.memory.requests[request];
    assert(slot.phase == .replicating and slot.id == state.replicator.id);
    const index = state.memory.replicator.?;
    slot.stop = cause;
    stop_module.drop_rows(state, index);
    const connection = state.connections.change(index);
    if (connection.phase == .open) connection.connection.clock_us = clock_us(state);
    connect.end_connection(state, connection);
    state.end_request(request, cause, state.replicator.replication.slot_outcome);
}

pub fn status(state: *const State) ?ReplicationStatus {
    if (find(state) == null) return null;
    const slot = state.connections.get(state.memory.replicator.?);
    const replication = &state.replicator.replication;
    return .{
        .is_replicating = slot.phase == .open and slot.is_ready and replication.purpose != .new_slot,
        .confirmed = replication.place.reported,
        .kept_bytes = replication.kept_bytes(),
        .limit_bytes = replication.limit_bytes,
        .last_failure = state.last_failures.getPtrConst(.replication).view(),
    };
}

const testing = std.testing;

test "a name of a slot has small letters, digits and underscores" {
    const longest = "a" ** connection_module.limits.name_bytes_max;
    for ([_][]const u8{ "search_2", "_", longest }) |name| try testing.expect(is_slot_name(name) and is_publication_name(name));
    for ([_][]const u8{ "", "Search", "a-b", "a\x00", longest ++ "a", "é" }) |name| try testing.expect(!is_slot_name(name));
    for ([_][]const u8{ "", "a\x00", longest ++ "a", "\xff" }) |name| try testing.expect(!is_publication_name(name));
    try testing.expect(is_publication_name("The \"items\" é"));
}
