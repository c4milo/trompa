//! The channels that a program listens to, and the one connection that receives them (docs/design.md §4, "LISTEN and
//! NOTIFY"). That connection runs one LISTEN or UNLISTEN at a time, and no request of the queue.
const std = @import("std");
const assert = std.debug.assert;
const connection_module = @import("connection");
const core = @import("core");
const connection_slot = @import("connection_slot.zig");
const event_module = @import("event.zig");
const limits = @import("limits.zig");
const pool_log = @import("pool_log.zig");
const request_slot = @import("request_slot.zig");
const submit = @import("pool_submit.zig");
const work = @import("pool_work.zig");
const ConnectionSlot = connection_slot.ConnectionSlot;
const Index = request_slot.Index;
const RequestSlot = request_slot.RequestSlot;
const State = @import("pool_state.zig").State;
const never = request_slot.never;

/// Takes a channel from the program. The LISTEN goes out when the connection has none before it.
pub fn listen(state: *State, name: []const u8, options: *const event_module.ListenOptions, now_ns: u64) event_module.ListenError!event_module.Handle {
    const slot = submit.claim(state, now_ns) catch |err| return switch (err) {
        error.Closed => error.Closed,
        else => error.QueueFull,
    };
    if (name.len == 0 or name.len > limits.channel_bytes_max) return error.InvalidChannel;
    if (std.mem.indexOfScalar(u8, name, 0) != null or !std.unicode.utf8ValidateSlice(name)) return error.InvalidChannel;
    if (find(state, name) != null) return error.AlreadyListening;
    slot.channel = write_channel(slot.memory, name);
    const index = submit.use(state, slot, &.{ .token = options.token, .deadline_ns = never });
    ask(state, index);
    return @enumFromInt(slot.id);
}

/// Copies the name, and writes the two commands behind it. The pool checks at compile time that they have space.
fn write_channel(memory: []u8, name: []const u8) RequestSlot.Channel {
    var writer: core.Writer = .init(memory);
    write_commands(&writer, name) catch unreachable;
    const unlisten = writer.written()[name.len..];
    return .{ .name = writer.written()[0..name.len], .unlisten = unlisten, .listen = unlisten["UN".len..] };
}

/// A quote in the name is two in SQL. The quotes also keep its capital letters.
fn write_commands(writer: *core.Writer, name: []const u8) core.Writer.Error!void {
    try writer.put(name);
    try writer.put("UNLISTEN \"");
    for (name) |byte| try writer.put(if (byte == '"') "\"\"" else &.{byte});
    try writer.put("\"");
}

/// The request that listens to the channel, until its final event is made.
fn find(state: *const State, name: []const u8) ?Index {
    for (state.memory.requests, 0..) |*slot, index| {
        const channel = if (slot.channel) |*channel| channel else continue;
        if (slot.phase != .ended and std.mem.eql(u8, channel.name, name)) return @intCast(index);
    }
    return null;
}

/// Lets the request wait for its next command.
fn ask(state: *State, index: Index) void {
    const slot = &state.memory.requests[index];
    slot.phase = .queued;
    slot.connection = null;
    state.commands.push(state.memory.requests, index);
}

/// Runs the next command, or a probe. The connection has nothing to do.
pub fn serve(state: *State, slot: *ConnectionSlot) void {
    assert(slot.own == .none and slot.running_count == 0);
    if (slot.is_retired) return slot.close(.closed, state.now.monotonic_ns);
    const index = state.commands.pop(state.memory.requests) orelse return work.probe_idle(state, slot);
    const request = &state.memory.requests[index];
    const channel = &request.channel.?;
    request.phase = .sent;
    request.connection = state.memory.listener.?;
    request.request = .{ .kind = .script, .script = if (request.stop == null) channel.listen else channel.unlisten };
    slot.running[0] = index;
    pool_log.on_sent(state, state.memory.listener.?, request);
    work.submit_own(state, slot, .command, &request.request, state.config.probe_wait_ns);
}

/// The server ran the command, or refused it, or it is gone.
pub fn on_ended(state: *State, slot: *ConnectionSlot, ended: *const connection_module.Ended) void {
    const index = slot.running[0];
    const request = &state.memory.requests[index];
    // `lose` takes care of what the session knew, and of this one too.
    if (slot.connection.is_closing()) return;
    if (ended.cause != null) {
        work.retire_standby(state, slot, ended);
        if (slot.is_retired) return ask(state, index);
        pool_log.on_answer(state, request);
        return work.give_end(state, state.memory.listener.?, index, .{ .failed = .{ .cause = .server, .outcome = .not_committed, .server = ended.server, .span = &request.span } });
    }
    if (request.request.script.ptr == request.channel.?.unlisten.ptr) return state.end_request(index, request.stop, .not_committed);
    // The program stopped it while the LISTEN ran.
    if (request.stop != null) return ask(state, index);
    work.stash_event(state, state.memory.listener.?, index, .listening);
    request.phase = .listening;
}

/// The session is gone, and it knew each channel. The next one gets them again.
pub fn lose(state: *State) void {
    for (state.memory.requests, 0..) |*slot, index| {
        if (slot.channel == null) continue;
        switch (slot.phase) {
            .sent, .listening => {},
            .queued => if (slot.stop == null) continue else state.commands.remove(state.memory.requests, @intCast(index)),
            .free, .open, .ending, .replicating, .ended => continue,
        }
        const cause: ?core.Cause = if (state.is_closing) .closed else slot.stop;
        if (cause) |reason| state.end_request(@intCast(index), reason, .not_committed) else ask(state, @intCast(index));
    }
}

/// Stops a request whose channel the session has. The final event comes with the end of the UNLISTEN.
pub fn stop(state: *State, index: Index, cause: core.Cause) void {
    const slot = &state.memory.requests[index];
    assert(slot.phase == .listening and slot.stop == null);
    slot.stop = cause;
    ask(state, index);
}

/// A notification of a channel that the program receives. Null for another one, whose LISTEN or UNLISTEN is on its way.
pub fn on_notification(state: *State, slot: *ConnectionSlot, notification: *const connection_module.Notification) void {
    const index = find(state, notification.channel) orelse return;
    if (state.memory.requests[index].phase != .listening) return;
    slot.notification = notification.*;
    work.stash_event(state, state.memory.listener.?, index, .{ .notification = &slot.notification });
}

const testing = std.testing;

test "each command has the name of its channel in quotes" {
    var memory: [limits.channel_request_bytes_max]u8 = undefined;
    const channel = write_channel(&memory, "Jobs \"new\"");
    try testing.expectEqualStrings("Jobs \"new\"", channel.name);
    try testing.expectEqualStrings("LISTEN \"Jobs \"\"new\"\"\"", channel.listen);
    try testing.expectEqualStrings("UNLISTEN \"Jobs \"\"new\"\"\"", channel.unlisten);
}

test "the longest name fits, when each byte of it is a quote" {
    var memory: [limits.channel_request_bytes_max]u8 = undefined;
    const name: [limits.channel_bytes_max]u8 = @splat('"');
    try testing.expectEqual(memory.len, name.len + write_channel(&memory, &name).unlisten.len);
}
