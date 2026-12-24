//! The numbers and the texts of TLS 1.3 (RFC 9846), and the name of PostgreSQL's protocol.
const stdx = @import("stdx");

/// The protocol that a session offers (protocol.sgml, "SSL Session Encryption"). A server with direct TLS
/// must select it.
pub const protocols = [_][]const u8{"postgresql"};

/// A record's header, and what sealing adds to a record in all: the header, the type and the tag
/// (RFC 9846 §5.2).
pub const header_bytes: usize = stdx.crypto.tls.plaintext_offset;
pub const record_overhead_bytes: usize = header_bytes + 1 + 16;

/// What the message Certificate has beside the certificates: its head, and what goes around each one of them
/// (RFC 9846 §4.5.1).
pub const certificate_head_bytes: usize = 4 + 1 + 3;
pub const certificate_entry_bytes: usize = 3 + 2;

/// The record that changes the keys. It goes out before what it is sealed with.
pub const key_update_bytes: usize = stdx.crypto.tls.key_update_record_len;

/// The record that holds an alert.
pub const alert_bytes: usize = stdx.crypto.tls.alert_record_len;
