//! tls: one TLS 1.3 session with a server (docs/design.md §10). stdx has the cryptography and the checks of
//! the certificates, and this module holds the client to what PostgreSQL and SCRAM need.
//!
//! - `session.zig` holds the session.
//! - `anchors.zig` reads the certificates that a program trusts.
//! - `client_certificate.zig` reads the one that a program shows, and its key.
const stdx = @import("stdx");
const anchors = @import("anchors.zig");
const client_certificate = @import("client_certificate.zig");
const session = @import("session.zig");

pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");
pub const Alert = session.Alert;
pub const Anchor = anchors.Anchor;
pub const ClientCertificate = client_certificate.ClientCertificate;
pub const Error = session.Error;
pub const Failure = session.Failure;
pub const Identity = client_certificate.Identity;
pub const Opened = session.Opened;
pub const Options = session.Options;
pub const Pin = session.Pin;
pub const Profile = anchors.Profile;
pub const Progress = session.Progress;
pub const HandshakeMemory = session.HandshakeMemory;
pub const Session = session.Session;
pub const Start = session.Start;
pub const Trust = session.Trust;
pub const read_anchors = anchors.read_anchors;
pub const sealed_bytes_max = session.sealed_bytes_max;

comptime {
    // This runs the comptime block of stdx's module, which defines the hook that its C calls.
    _ = stdx.crypto;
}

test {
    _ = anchors;
    _ = session;
}
