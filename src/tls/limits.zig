//! The bounds of a TLS session (docs/design.md §12).
const constants = @import("constants.zig");
const stdx = @import("stdx");

/// The most roots that a program trusts. A system's own list has about 150.
pub const anchors_max: usize = 256;

/// The longest record: its header, 16,384 bytes, and 256 that sealing can add (RFC 9846 §5.2).
pub const record_bytes_max: usize = constants.header_bytes + 16_384 + 256;

/// The memory for the longest message of a handshake: a chain of four certificates of 3,072 bytes, which is
/// stdx's own limit for each. A handshake needs it twice, because it also keeps the certificates.
pub const handshake_bytes_max: usize = 20_480;

/// The client's first message with the longest name of a server, in its record.
pub const flight_bytes_max: usize = constants.header_bytes + stdx.crypto.tls.c.CH_TX_HELLO;

/// The most certificates that a client shows, its own first, and the bytes of them all. One with an RSA key of 4,096
/// bits has about 2,000 bytes.
pub const client_certificates_max: usize = 4;
pub const client_certificates_bytes_max: usize = 8192;

/// CertificateVerify with its longest signature, which is of RSA with 4,096 bits, and Finished with its longest hash
/// (RFC 9846 §4.5.2 and §4.5.3).
const certificate_verify_bytes_max: usize = 4 + 2 + 2 + stdx.crypto.tls.c.CH_RSA_MODULUS_MAX;
const finished_bytes_max: usize = 4 + stdx.crypto.hash.Sha384.digest_len;

/// The messages that show them.
const shown_messages_bytes_max: usize = constants.certificate_head_bytes + client_certificates_max * constants.certificate_entry_bytes +
    client_certificates_bytes_max + certificate_verify_bytes_max + finished_bytes_max;

/// The records of these messages. stdx fills each one but the last, and none is shorter than what a server can ask for.
const shown_bytes_max: usize = shown_messages_bytes_max + (shown_messages_bytes_max / peer_record_bytes_least + 1) * constants.record_overhead_bytes;

/// The output of a session that shows a certificate. Its first message can still be there when the server answers.
pub const shown_flight_bytes_max: usize = flight_bytes_max + shown_bytes_max;

/// The shortest record that a server can ask for (RFC 8449). PostgreSQL's asks for nothing. A shorter one
/// would grow what the client sends without a bound that is known at compile time.
pub const peer_record_bytes_least: usize = 512;

/// The longest hash of a certificate (RFC 5929 §4.1).
pub const end_point_bytes_max: usize = stdx.crypto.scram.tls_server_end_point_len_max;
