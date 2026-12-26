//! The bounds of the driver (docs/design.md §12).

/// The addresses of one family that the driver keeps for a name. It is what the pool takes in all, so a name with
/// one family alone loses none.
pub const family_addresses_max: usize = 16;

/// The endpoints of a pool, which `trompa.Config` checks.
pub const endpoints_max: usize = 8;

/// The longest line of a hosts file that is read. hosts(5) gives no limit. A line has a few names, and one of DNS has
/// 255 bytes at most.
pub const hosts_line_bytes_max: usize = 4096;
/// A file that blocks advertisers can have hundreds of thousands of lines.
pub const hosts_lines_max: usize = 1_000_000;

/// What is read of resolv.conf, in whole lines. cocuyo reads 256 lines of it.
pub const resolv_conf_bytes_max: usize = 16_384;

/// The questions that wait for one name: one for each family.
pub const questions_per_name_max: usize = 2;

/// The buffers that the answers of a name server lie in. The client reads each answer before the next tick.
pub const datagram_buffers_max: u16 = 8;
pub const stream_buffers_max: u16 = 2;

/// The buffers for short answers that the connections of a driver share. The driver copies an answer in the round in which
/// it came, so few are in use at one time. The loop asks for a power of two.
pub const shared_buffers_max: u16 = 32;
/// A row of a few columns, or a batch of them, fits. The copy of more bytes costs what it saves.
pub const shared_buffer_bytes_max: u32 = 2048;
/// The short answers in a row after which a connection leaves its receive in the loop. A login has fewer.
pub const short_answers_min: u8 = 4;

/// The events that one run of a driver on a shared loop takes. One of them can decrypt a TLS record of 16 KiB, so a run
/// has 128 KiB at most, and the other parts of the program then have their turn. It is chosen and not measured.
pub const shared_events_per_run_max: u16 = 8;

/// The events of the loop that `wait` takes in one tick. More wait for the next one.
pub const events_per_tick_max: usize = 64;

/// The longest name of a table of versions. PostgreSQL cuts a name after 63 bytes (NAMEDATALEN of pg_config_manual.h), and
/// the name of the key has `_pkey` more.
pub const schema_table_bytes_max: usize = 58;

/// The tokens under this are of the program's own requests, on a client that has polled queries. The token of a polled
/// query is an address, and no program has memory in the first page.
pub const own_tokens_max: u64 = 4096;
