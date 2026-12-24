//! The certificate that the connections show, and the one before it, which a handshake can still read (docs/design.md §10,
//! "A certificate of the client").
const assert = @import("std").debug.assert;
const tls = @import("tls");
const config_module = @import("config.zig");
const limits = @import("limits.zig");
const State = @import("pool_state.zig").State;

pub const Error = error{
    /// A text is not what `ClientCertificate` asks for, or the key is of another certificate.
    InvalidClientCertificate,
    /// `Config.client_certificate` is null.
    LoginTakesNoCertificate,
    /// A handshake still reads the certificate before the last one. It is over within `Config.startup_ns`.
    HandshakeRunning,
};

/// Reads the certificate of the configuration, whose texts can go after this.
pub fn init(state: *State) config_module.InitError!void {
    assert(state.memory.identities.len == limits.identities_max);
    for (state.memory.identities) |*identity| identity.* = .{};
    const certificate = &(state.config.client_certificate orelse return);
    state.memory.identities[0].read(state.crypto, certificate) catch return error.InvalidClientCertificate;
    state.config.client_certificate = null;
    state.identity = 0;
}

/// Each handshake that starts from now on shows `certificate`. After an error, it shows the one from before.
pub fn replace(state: *State, certificate: *const tls.ClientCertificate) Error!void {
    const before = state.identity orelse return error.LoginTakesNoCertificate;
    // A pool that closes logs in no more.
    if (state.is_closing) return;
    const after: u8 = @intCast(limits.identities_max - 1 - before);
    if (is_read(state, after)) return error.HandshakeRunning;
    state.memory.identities[after].read(state.crypto, certificate) catch return error.InvalidClientCertificate;
    state.identity = after;
    if (!is_read(state, before)) state.memory.identities[before].wipe();
}

/// Whether a handshake can still read the identity.
fn is_read(state: *const State, identity: u8) bool {
    for (state.connections.all()) |*slot| {
        if (slot.handshake != null and slot.identity == identity) return true;
    }
    return false;
}

/// What a TLS session shows. The slot remembers it for as long as it has the memory of a handshake.
pub fn take(state: *const State, slot: *@import("connection_slot.zig").ConnectionSlot) ?*const tls.Identity {
    slot.identity = state.identity;
    return &state.memory.identities[state.identity orelse return null];
}

pub fn wipe(state: *State) void {
    for (state.memory.identities) |*identity| identity.wipe();
}
