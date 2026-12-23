//! The bounds of the loopback servers. A test has a few connections, and the messages of the simulated server fit
//! in one buffer.

pub const peers_max: usize = 16;
pub const backlog_max: u31 = 16;
pub const chunk_bytes_max: usize = 16_384;

/// What the server has in the loop: the accept, and for each connection a receive, a send and a close.
pub const server_operations_max: u32 = 1 + 3 * @as(u32, peers_max);

/// The questions that the name server holds, and what it has in the loop: the receive, and an answer for each.
pub const questions_max: u16 = 16;
pub const name_server_operations_max: u32 = 1 + @as(u32, questions_max);
/// The longest name in a question, as text.
pub const name_bytes_max: usize = 255;
/// The longest message that a server without extensions sends (RFC 1035 §4.2.1).
pub const message_bytes_max: usize = 512;
/// A buffer of the loop: a message, and what rotor puts before it.
pub const buffer_bytes_max: u32 = 2048;
