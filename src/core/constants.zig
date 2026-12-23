//! The sizes of the protocol that more than one module reads. Limits are in `limits.zig`.

/// The characters of a SQLSTATE code (PostgreSQL's documentation, appendix "PostgreSQL Error Codes").
pub const sql_state_bytes: usize = 5;

/// The characters of a SQLSTATE's class, the first of its code.
pub const sql_state_class_bytes: usize = 2;

/// The byte that ends a string (protocol.sgml, "Message Data Types": a null-terminated string).
pub const string_end: u8 = 0;

/// The length that stands for NULL in place of a value (protocol.sgml, "Bind" and "DataRow"). An array
/// uses it for an element too.
pub const null_length: i32 = -1;

/// The bytes of an IPv6 address, and those of an IPv4 address.
pub const address_bytes: usize = 16;
pub const address_ipv4_bytes: usize = 4;
