//! The bounds of a login with SCRAM (docs/design.md §12).
const std = @import("std");
const constants = @import("constants.zig");
const stdx = @import("stdx");

/// The longest password. PostgreSQL has no limit of its own.
pub const password_bytes_max: usize = 1024;

/// The longest message of the server. PostgreSQL's own messages have about 100 bytes.
pub const message_bytes_max: usize = 2048;

/// The longest nonce, the client's part included. PostgreSQL's has 48 characters.
pub const nonce_bytes_max: usize = 256;

/// The longest salt. PostgreSQL's has 16 bytes.
pub const salt_bytes_max: usize = 128;

/// The longest hash of a certificate for the channel binding: a SHA-512 digest (RFC 5929 §4.1).
pub const end_point_bytes_max: usize = 64;

/// The iterations of one step of the key. One iteration takes about 1 us, so a step takes about 0.25 ms.
pub const step_iterations_max: u32 = 256;

/// The base64 text of the longest "cbind-input" (RFC 5802 §7).
pub const binding_text_bytes_max: usize = stdx.crypto.scram.base64_len(constants.header_end_point.len + end_point_bytes_max);

/// The client's last message without its proof, and with it. The first message is shorter.
pub const unproved_bytes_max: usize = "c=".len + binding_text_bytes_max + ",r=".len + nonce_bytes_max;
pub const client_message_bytes_max: usize = unproved_bytes_max + ",p=".len + stdx.crypto.scram.base64_len(constants.digest_bytes);

/// The longest text that a server stores for a password. It has no quote and no backslash, so it can stand between
/// quotes in SQL.
pub const stored_password_bytes_max: usize = constants.stored_scheme.len + std.fmt.count("{d}", .{constants.iterations_max_default}) +
    ":".len + stdx.crypto.scram.base64_len(constants.stored_salt_bytes) + "$".len + stdx.crypto.scram.base64_len(constants.digest_bytes) + ":".len + stdx.crypto.scram.base64_len(constants.digest_bytes);
