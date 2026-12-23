//! The numbers of the protocol. Limits are in `limits.zig`. Each name comes from PostgreSQL's
//! documentation, docs/specs/protocol.sgml, "Message Formats".

/// The byte that says what a message is.
pub const tag_bytes: usize = 1;
/// A message's length: an Int32 that counts itself and the body, and not the tag.
pub const length_bytes: usize = @sizeOf(i32);
pub const header_bytes: usize = tag_bytes + length_bytes;

/// The versions of the protocol: the major version in the first two bytes, the minor in the last two.
pub const protocol_3_0: u32 = 0x0003_0000;
pub const protocol_3_2: u32 = 0x0003_0002;

/// The numbers that a client sends in place of a version ("CancelRequest" and "SSLRequest").
pub const cancel_request_code: u32 = 80_877_102;
pub const tls_request_code: u32 = 80_877_103;
pub const tls_request_bytes: usize = length_bytes + @sizeOf(u32);

/// The kinds of "Authentication" message that this library reads. Each other number is a method that
/// it does not support.
pub const authentication_ok: u32 = 0;
pub const authentication_cleartext_password: u32 = 3;
pub const authentication_sasl: u32 = 10;
pub const authentication_sasl_continue: u32 = 11;
pub const authentication_sasl_final: u32 = 12;

/// The names of the SASL mechanisms ("SASL Authentication"). The second binds the login to the TLS connection, and
/// the third takes a token.
pub const mechanism_scram_sha_256 = "SCRAM-SHA-256";
pub const mechanism_scram_sha_256_plus = "SCRAM-SHA-256-PLUS";
pub const mechanism_oauthbearer = "OAUTHBEARER";

/// What stands before and after the token in the first message of OAUTHBEARER (RFC 7628 §3.1). The header says that the
/// client binds the login to nothing, because this mechanism cannot.
pub const oauth_token_prefix = "n,," ++ oauth_separator ++ "auth=Bearer ";
pub const oauth_token_suffix = oauth_separator ++ oauth_separator;
/// The answer to a server that refused the token. It then ends the login with an error (RFC 7628 §3.2.3).
pub const oauth_separator = "\x01";

/// The bytes of a type's id, and of a format code.
pub const type_id_bytes: usize = @sizeOf(u32);
pub const format_bytes: usize = @sizeOf(u16);

/// The row count of "Execute" that stands for no limit.
pub const execute_all_rows: i32 = 0;

/// The parts of a decimal number in a command tag.
pub const decimal_base: u64 = 10;
