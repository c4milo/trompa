//! The numbers of the protocol that a server uses (docs/specs/protocol.sgml, "Message Formats"). They
//! are apart from those of `wire`, so that a wrong number there does not hide behind the same one here.

pub const length_bytes: usize = 4;
pub const header_bytes: usize = 5;

pub const protocol_3_0: u32 = 196_608;
pub const cancel_request: u32 = 80_877_102;
pub const tls_request: u32 = 80_877_103;
pub const tls_request_bytes: usize = 8;
/// The bits of a version that hold its minor version, and its major version when shifted down.
pub const minor_version_mask: u32 = 0xffff;
pub const major_version_shift: u5 = 16;
pub const major_version: u32 = 3;

pub const kind_statement: u8 = 'S';
pub const kind_portal: u8 = 'P';
pub const refuse_tls: u8 = 'N';
pub const accept_tls: u8 = 'S';

/// The protocol that a server selects in TLS (protocol.sgml, "SSL Session Encryption").
pub const tls_protocol: []const u8 = "postgresql";

/// What a client and a server say in a login (protocol.sgml, "AuthenticationSASL"; RFC 5802 §7).
pub const authentication_cleartext: u32 = 3;
pub const authentication_sasl: u32 = 10;
pub const authentication_sasl_continue: u32 = 11;
pub const authentication_sasl_final: u32 = 12;
pub const mechanism: []const u8 = "SCRAM-SHA-256";
pub const mechanism_plus: []const u8 = "SCRAM-SHA-256-PLUS";

/// A login with a token (RFC 7628 §3.1).
pub const mechanism_oauth: []const u8 = "OAUTHBEARER";
pub const oauth_separator: []const u8 = "\x01";
pub const oauth_first_start: []const u8 = "n,," ++ oauth_separator ++ "auth=Bearer ";
/// What `generate_error_response` in auth-oauth.c writes.
pub const token_demand: []const u8 =
    \\{ "status": "invalid_token", "openid-configuration": "https://issuer.example/.well-known/openid-configuration", "scope": "database" }
;
pub const header_unbound: []const u8 = "n,,";
pub const header_not_offered: []const u8 = "y,,";
pub const header_bound: []const u8 = "p=tls-server-end-point,,";
pub const first_start: []const u8 = "n=,r=";

/// The count of a server that a test logs in to. PostgreSQL's is 4,096, which takes long at each byte.
pub const login_iterations: u32 = 2;

/// The start of the data of a COPY in the binary format, and the count of fields that stands behind its last row
/// (docs/specs/copy.sgml, "Binary Format").
pub const copy_signature: []const u8 = "PGCOPY\n\xff\r\n\x00";
pub const copy_trailer: i16 = -1;

/// A server sends what it has when its buffer is full (src/backend/libpq/pqcomm.c, `PQ_SEND_BUFFER_SIZE`).
pub const send_buffer_bytes: usize = 8192;

pub const nanoseconds_per_millisecond: u64 = 1_000_000;
pub const decimal: u8 = 10;
pub const state_code_bytes: usize = 5;

/// The ids of the types whose text the server writes (pg_type.dat).
pub const type_id_int8: u32 = 20;
pub const type_id_int4: u32 = 23;
pub const type_id_timestamptz: u32 = 1184;
