//! The numbers of the protocol that a server uses (docs/specs/protocol.sgml, "Message Formats"). They
//! are apart from those of `wire`, so that a wrong number there does not hide behind the same one here.

pub const length_bytes: usize = 4;
pub const header_bytes: usize = 5;

pub const protocol_3_0: u32 = 196_608;
pub const cancel_request: u32 = 80_877_102;
pub const tls_request: u32 = 80_877_103;
/// The bits of a version that hold its minor version, and its major version when shifted down.
pub const minor_version_mask: u32 = 0xffff;
pub const major_version_shift: u5 = 16;
pub const major_version: u32 = 3;

pub const kind_statement: u8 = 'S';
pub const kind_portal: u8 = 'P';
pub const refuse_tls: u8 = 'N';

pub const nanoseconds_per_millisecond: u64 = 1_000_000;
pub const decimal: u8 = 10;
pub const state_code_bytes: usize = 5;
