//! The certificate that the connections show, and the one before it, which a handshake can still read (docs/design.md §10,
//! "A certificate of the client").
const assert = @import("std").debug.assert;
const tls = @import("tls");
const config_module = @import("config.zig");
const limits = @import("limits.zig");
const ConnectionSlot = @import("connection_slot.zig").ConnectionSlot;
const State = @import("pool_state.zig").State;

pub const Error = error{
    /// A text is not what `ClientCertificate` asks for, or the key is of another certificate.
    InvalidClientCertificate,
    /// `Config.client_certificate` is null.
    NoClientCertificate,
    /// A handshake still reads the certificate before the last one. It is over within `Config.startup_ns`.
    HandshakeRunning,
};

/// Reads the certificate of the configuration, whose texts can go after this.
pub fn init(state: *State) config_module.InitError!void {
    // The rest of an identity is written when the pool reads a certificate, so a pool that has none does not pay for it.
    for (state.memory.identities) |*identity| identity.kind = .none;
    const certificate = &(state.config.client_certificate orelse return);
    state.memory.identities[0].read(state.crypto, certificate) catch return error.InvalidClientCertificate;
    state.config.client_certificate = null;
    state.identity = 0;
}

/// Each handshake that starts from now on shows `certificate`. After an error, it shows the one from before.
pub fn replace(state: *State, certificate: *const tls.ClientCertificate) Error!void {
    const before = state.identity orelse return error.NoClientCertificate;
    // A pool that closes logs in no more.
    if (state.is_closing) return;
    const after: u8 = @intCast(limits.identities_max - 1 - before);
    if (is_in_use(state, after)) return error.HandshakeRunning;
    assert(state.memory.identities[after].kind == .none);
    state.memory.identities[after].read(state.crypto, certificate) catch return error.InvalidClientCertificate;
    state.identity = after;
    wipe_unused(state, before);
}

/// The handshake of the slot is over, so it reads its certificate no more.
pub fn release(state: *State, slot: *ConnectionSlot) void {
    const identity = slot.identity orelse return;
    slot.identity = null;
    wipe_unused(state, identity);
}

/// Wipes an identity that no handshake reads now, and that none will.
fn wipe_unused(state: *State, identity: u8) void {
    if (identity != state.identity and !is_in_use(state, identity)) state.memory.identities[identity].wipe();
}

/// Whether a handshake can still read the identity.
fn is_in_use(state: *const State, identity: u8) bool {
    for (state.connections.all()) |*slot| if (slot.identity == identity) return true;
    return false;
}

pub fn wipe(state: *State) void {
    // A pool that never had a certificate has no key.
    if (state.identity == null) return;
    for (state.memory.identities) |*identity| identity.wipe();
}
