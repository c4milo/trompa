//! The constants of the loopback servers that are no limit.

/// The high half of the `user_data` of each server, in ASCII: "sim", "s2m", "s3m", "rep" and "dns".
pub const server_tag: u32 = 0x73696d;
pub const other_server_tag: u32 = 0x73326d;
pub const third_server_tag: u32 = 0x73336d;
/// A replica of the first server.
pub const replica_tag: u32 = 0x726570;
pub const name_server_tag: u32 = 0x646e73;
pub const tag_shift: u6 = 32;
pub const kind_shift: u6 = 8;

pub const loopback_ipv4: [4]u8 = .{ 127, 0, 0, 1 };
pub const loopback_ipv6: [16]u8 = .{0} ** 15 ++ .{1};

/// The parts of a DNS message (RFC 1035 §4.1), by their places.
pub const header_bytes: usize = 12;
pub const flags_at: usize = 2;
pub const answer_count_at: usize = 6;
pub const authority_count_at: usize = 8;
/// The type and the class after the name of a question.
pub const question_end_bytes: usize = 4;
/// The bits of a response, of an authoritative one, and of the recursion that the client asked for.
pub const response_flags: u16 = 0x8400;
pub const recursion_flag: u16 = 0x0100;
pub const no_such_name: u16 = 3;
/// A name that is the one of the question: a pointer to it (RFC 1035 §4.1.4).
pub const question_name_pointer: u16 = 0xc00c;
pub const class_internet: u16 = 1;
pub const type_a: u16 = 1;
pub const type_aaaa: u16 = 28;
pub const ttl_seconds: u32 = 1;
