//! scram: the client's side of SCRAM-SHA-256 and SCRAM-SHA-256-PLUS (docs/design.md §10). stdx has the
//! hashes, the compare in constant time and base64.
//!
//! - `exchange.zig` holds one login.
//! - `keys.zig` derives its keys in steps, and keeps those of the last login.
//! - `server_message.zig` reads what the server sends.
//! - `stored_password.zig` writes what a server stores for a password.
const stdx = @import("stdx");
const exchange = @import("exchange.zig");

pub const constants = @import("constants.zig");
/// Logins at a real server, for the tests of other modules too.
pub const recorded_logins = @import("recorded_logins.zig");
pub const limits = @import("limits.zig");
pub const server_message = @import("server_message.zig");
pub const stored_password = @import("stored_password.zig");
pub const Error = exchange.Error;
pub const Exchange = exchange.Exchange;
pub const KeyCache = @import("keys.zig").KeyCache;
pub const Mechanism = exchange.Mechanism;
pub const Offer = exchange.Offer;
pub const Options = exchange.Options;
pub const check_password = exchange.check_password;

comptime {
    // This runs the comptime block of stdx's module, which defines the hook that its C calls.
    _ = stdx.crypto;
}

test {
    _ = @import("exchange_test.zig");
    _ = @import("hmac.zig");
    _ = @import("keys.zig");
    _ = server_message;
    _ = stored_password;
}
