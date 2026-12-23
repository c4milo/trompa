//! How a connection receives when its answers are short (docs/design.md §4).
//!
//! A receive into the connection's own input is one operation for each answer. The kernel pays for its start and its end.
//! After a few short answers, the connection leaves one receive in the loop for all that come. The kernel then writes each
//! answer into a buffer that the connections share, and the driver copies it from there. A short copy costs less than an
//! operation. A long copy costs more, so a long answer ends that receive.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const trompa = @import("trompa");
const limits = @import("limits.zig");

/// How one connection receives.
pub const Receiving = struct {
    /// Where the pool wants the next bytes, until it has them.
    wanted: ?[]u8 = null,
    /// The receive that stays in the loop.
    staying: ?rotor.Handle = null,
    /// Whether the driver has asked the loop to end it.
    is_ending: bool = false,
    /// How many answers in a row were short, up to `short_answers_min`.
    short_count: u8 = 0,
    /// The buffers whose bytes the pool does not have yet, in their order.
    first_kept: ?u16 = null,
    last_kept: ?u16 = null,
    /// How the stream ended, after the bytes of those buffers.
    end: ?trompa.Result = null,

    /// Takes the size of an answer that came in the connection's own input. Null is a failure.
    pub fn note(self: *Receiving, count: ?usize) void {
        const is_short = (count orelse limits.shared_buffer_bytes_max) < limits.shared_buffer_bytes_max;
        self.short_count = if (is_short) @min(self.short_count + 1, limits.short_answers_min) else 0;
    }

    /// Whether the next receive is to stay.
    pub fn has_short_answers(self: *const Receiving) bool {
        return self.short_count == limits.short_answers_min;
    }
};

/// The bytes of a buffer that the pool does not have yet.
const Kept = struct { start: usize, end: usize, next: ?u16 };

/// The buffers that the connections of a driver share. The kernel knows their place, so they do not move.
pub const SharedBuffers = struct {
    /// The loop gives it once, at the first need.
    group: ?rotor.BufferGroup = null,
    /// Whether the loop has the buffers.
    is_provided: bool = false,
    /// Whether the loop or the kernel has refused them. Then each receive is one of its own.
    is_refused: bool = false,
    kept: [limits.shared_buffers_max]Kept = undefined,
    /// How many buffers the connections have.
    kept_count: usize = 0,
    memory: [group_bytes + rotor.buffers.group_alignment]u8 = undefined,

    const group_bytes: usize = rotor.buffers.group_bytes(limits.shared_buffers_max, limits.shared_buffer_bytes_max);

    /// Starts the receive that stays. False when the connection must receive by itself.
    pub fn start(self: *SharedBuffers, loop: *rotor.Loop, receiving: *Receiving, user_data: u64, descriptor: rotor.Descriptor) bool {
        assert(receiving.staying == null and receiving.first_kept == null);
        if (!self.provide(loop)) return false;
        var handles: [1]rotor.Handle = undefined;
        if (loop.submit(&.{.receive_group(user_data, descriptor, self.group.?)}, &handles) == 0) return false;
        receiving.staying = handles[0];
        receiving.is_ending = false;
        return true;
    }

    fn provide(self: *SharedBuffers, loop: *rotor.Loop) bool {
        if (self.is_provided) return true;
        if (self.is_refused) return false;
        self.is_refused = true;
        if (self.group == null) self.group = loop.reserve_buffer_group() catch return false;
        // The alignment is too large for a variable of the program, so the buffers find it in their own memory.
        const aligned = std.mem.alignInSlice(@as([]u8, &self.memory), rotor.buffers.group_alignment).?;
        loop.provide_buffers(self.group.?, aligned[0..group_bytes], limits.shared_buffers_max, limits.shared_buffer_bytes_max) catch return false;
        self.is_refused = false;
        self.is_provided = true;
        return true;
    }

    /// Takes the buffers back from the loop. No connection has a receive that stays.
    pub fn release(self: *SharedBuffers, loop: *rotor.Loop) void {
        assert(self.kept_count == 0);
        if (self.is_provided) loop.release_buffers(self.group.?);
        self.is_provided = false;
    }

    /// Takes an event of the receive that stays.
    pub fn apply(self: *SharedBuffers, loop: *rotor.Loop, receiving: *Receiving, event: rotor.Event) void {
        assert(receiving.staying != null and receiving.end == null);
        if (event.is_final()) receiving.staying = null;
        const count = event.outcome() catch |err| {
            // The first says that the other connections have each buffer. The second is the driver's own cancel, or a close.
            if (err != error.BuffersExhausted and err != error.Canceled) receiving.end = .failed;
            receiving.short_count = 0;
            return;
        };
        if (!event.flags.buffer) {
            assert(count == 0);
            receiving.end = .{ .received = 0 };
            return;
        }
        const is_behind = receiving.first_kept != null;
        self.keep(receiving, event.flags.buffer_id, count);
        // A full buffer is a part of a long answer. A connection that is behind waits for its program, and it must not take
        // the buffers of the others.
        if (count == limits.shared_buffer_bytes_max or is_behind) stop(loop, receiving);
    }

    fn keep(self: *SharedBuffers, receiving: *Receiving, id: u16, count: usize) void {
        self.kept[id] = .{ .start = 0, .end = count, .next = null };
        if (receiving.last_kept) |last| self.kept[last].next = id else receiving.first_kept = id;
        receiving.last_kept = id;
        self.kept_count += 1;
    }

    fn stop(loop: *rotor.Loop, receiving: *Receiving) void {
        const handle = receiving.staying orelse return;
        if (receiving.is_ending) return;
        receiving.is_ending = true;
        loop.cancel(handle);
    }

    /// Copies what the connection has to `bytes`, and returns the count.
    pub fn take(self: *SharedBuffers, loop: *rotor.Loop, receiving: *Receiving, bytes: []u8) usize {
        var count: usize = 0;
        for (0..limits.shared_buffers_max) |_| {
            const id = receiving.first_kept orelse break;
            const kept = &self.kept[id];
            const part_bytes = @min(kept.end - kept.start, bytes.len - count);
            @memcpy(bytes[count..][0..part_bytes], loop.provided_buffer(self.group.?, id)[kept.start..][0..part_bytes]);
            count += part_bytes;
            kept.start += part_bytes;
            if (kept.start < kept.end) break;
            self.give_back(loop, receiving, id);
        }
        return count;
    }

    /// Gives back each buffer of a connection that ends.
    pub fn drop(self: *SharedBuffers, loop: *rotor.Loop, receiving: *Receiving) void {
        for (0..limits.shared_buffers_max) |_| self.give_back(loop, receiving, receiving.first_kept orelse return);
        assert(receiving.first_kept == null);
    }

    fn give_back(self: *SharedBuffers, loop: *rotor.Loop, receiving: *Receiving, id: u16) void {
        assert(receiving.first_kept == id);
        receiving.first_kept = self.kept[id].next;
        if (receiving.first_kept == null) receiving.last_kept = null;
        self.kept_count -= 1;
        loop.give_back_buffer(self.group.?, id);
    }
};
