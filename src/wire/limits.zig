//! The bounds that the codec holds (docs/design.md §12).
const std = @import("std");

/// The longest message that a length can count: an Int32, which counts its own four bytes.
pub const message_length_max: usize = std.math.maxInt(i32);

/// The shortest and the longest secret of a "BackendKeyData" message, from the protocol's
/// documentation of version 3.2. Version 3.0 always has 4 bytes.
pub const cancel_key_bytes_min: usize = 4;
pub const cancel_key_bytes_max: usize = 256;

/// The most fields in an error or a notice. PostgreSQL 18 defines 18 kinds of field ("Error and Notice
/// Message Fields"), and sends each once at most. The rest is space for new kinds.
pub const report_fields_max: usize = 32;

/// The most SASL mechanisms that a server can offer. PostgreSQL 18 has three.
pub const sasl_mechanisms_max: usize = 16;
