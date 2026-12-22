//! The sizes of PostgreSQL's binary values. The rules are in the `_send` and `_recv` functions of
//! PostgreSQL's source, src/backend/utils/adt/.
const std = @import("std");

pub const microseconds_per_second: i64 = 1_000_000;
pub const microseconds_per_day: i64 = 86_400 * microseconds_per_second;

/// The microseconds from 1970, where Unix time starts, to 2000, where a timestamp of PostgreSQL starts
/// (src/include/datatype/timestamp.h: UNIX_EPOCH_JDATE is 2,440,588 and POSTGRES_EPOCH_JDATE is
/// 2,451,545, in days).
pub const postgres_epoch_microseconds: i64 = (2_451_545 - 2_440_588) * microseconds_per_day;

/// The numbers that stand for `infinity` and `-infinity` in place of a time (timestamp.h, DT_NOEND and
/// DT_NOBEGIN).
pub const time_infinity: i64 = std.math.maxInt(i64);
pub const time_negative_infinity: i64 = std.math.minInt(i64);

/// The byte before the text of a `jsonb` (jsonb.c, `jsonb_send`).
pub const jsonb_version: u8 = 1;

/// A UUID's bytes, and its text: two digits for each byte, and four hyphens (RFC 9562 §4).
pub const uuid_bytes: usize = 16;
pub const uuid_text_bytes: usize = 36;
/// The bytes of a UUID that a hyphen comes before.
pub const uuid_hyphen_before: [4]usize = .{ 4, 6, 8, 10 };

/// The digits of one byte in hexadecimal.
pub const hexadecimal_digits: usize = 2;
pub const hexadecimal_base: u8 = 16;

/// The flags of an array (arrayfuncs.c, `array_send`): whether an element is NULL.
pub const array_without_null: u32 = 0;
pub const array_with_null: u32 = 1;

/// The index of an array's first element in SQL, when nothing says another one.
pub const array_first_index: i32 = 1;
