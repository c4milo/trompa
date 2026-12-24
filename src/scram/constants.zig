//! The numbers and the texts of SCRAM-SHA-256 (RFC 5802, RFC 7677), and the defaults.

/// The random bytes of the client's nonce, as many as libpq draws. Their base64 text has 24 characters.
pub const entropy_bytes: usize = 18;

/// A digest, a key and a signature of SHA-256 (RFC 7677 §3).
pub const digest_bytes: usize = 32;

/// The block of SHA-256, and the two bytes that HMAC adds to its key (RFC 2104 §2).
pub const block_bytes: usize = 64;
pub const inner_pad: u8 = 0x36;
pub const outer_pad: u8 = 0x5c;

/// The index of the one block that SCRAM derives (RFC 5802 §2.2, "INT(1)").
pub const first_block: []const u8 = "\x00\x00\x00\x01";

/// What the client signs to make its key, and what the server signs to make its own (RFC 5802 §3).
pub const client_key_text: []const u8 = "Client Key";
pub const server_key_text: []const u8 = "Server Key";

/// The start of the client's first message (RFC 5802 §7, "gs2-header"): the client cannot bind the
/// channel, or it could and the server does not offer that, or it does.
pub const header_unbound: []const u8 = "n,,";
pub const header_not_offered: []const u8 = "y,,";
pub const header_end_point: []const u8 = "p=tls-server-end-point,,";

/// The user in the client's first message. PostgreSQL takes the user of the startup message, and ignores
/// this one (protocol.sgml, "SCRAM-SHA-256 Authentication").
pub const user: []const u8 = "n=,";

/// RFC 7677 §4 asks a server for 4,096 iterations or more.
pub const iterations_min_default: u32 = 4096;

/// About 0.1 s of work for one login. A server that asks for more could keep the program busy.
pub const iterations_max_default: u32 = 100_000;

/// The start of the text that PostgreSQL stores for a password, and the salt that its server draws for one
/// (scram-common.c, `scram_build_secret`, and scram-common.h, `SCRAM_DEFAULT_SALT_LEN`).
pub const stored_scheme: []const u8 = "SCRAM-SHA-256$";
pub const stored_salt_bytes: usize = 16;
