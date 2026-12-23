//! A send that the driver makes itself, between two ticks of the loop (docs/design.md §4).
//!
//! Most sends are short, and the socket takes them at once. As an operation of the loop, such a send ends at the next tick.
//! That end alone would wake the loop once more for each round, and it tells the program nothing.
const std = @import("std");
const builtin = @import("builtin");
const rotor = @import("rotor");
const system = std.posix.system;

/// The call never waits. A stream that broke gives an error and no signal: on macOS, rotor asked for that when it opened
/// the socket.
const flags: u32 = system.MSG.DONTWAIT | if (builtin.os.tag == .linux) system.MSG.NOSIGNAL else 0;

/// Sends what the socket takes now, and returns the count. With null, the loop makes this send: it waits for the space, or it
/// says how the stream broke.
pub fn send_now(descriptor: rotor.Descriptor, bytes: []const u8) ?usize {
    std.debug.assert(bytes.len > 0);
    const answer = system.sendto(descriptor, bytes.ptr, bytes.len, flags, null, 0);
    if (std.posix.errno(answer) != .SUCCESS) return null;
    const count: usize = @intCast(answer);
    std.debug.assert(count <= bytes.len);
    return count;
}
