//! The sizes of PostgreSQL's binary values. The rules are in the `_send` and `_recv` functions of
//! PostgreSQL's source, src/backend/utils/adt/.
const std = @import("std");

pub const microseconds_per_second: i64 = 1_000_000;
/// The digits of a fraction of a second.
pub const microsecond_digits: usize = 6;
pub const seconds_per_minute: i64 = 60;
pub const minutes_per_hour: i64 = 60;
pub const seconds_per_day: i64 = 86_400;
pub const microseconds_per_day: i64 = seconds_per_day * microseconds_per_second;

/// The days and the microseconds from 1970, where Unix time starts, to 2000, where PostgreSQL's dates and
/// timestamps start (src/include/datatype/timestamp.h: UNIX_EPOCH_JDATE is 2,440,588 and POSTGRES_EPOCH_JDATE is
/// 2,451,545, in days).
pub const postgres_epoch_days: i32 = 2_451_545 - 2_440_588;
pub const postgres_epoch_microseconds: i64 = postgres_epoch_days * microseconds_per_day;

/// The numbers that stand for `infinity` and `-infinity` in place of a time (timestamp.h, DT_NOEND and
/// DT_NOBEGIN).
pub const time_infinity: i64 = std.math.maxInt(i64);
pub const time_negative_infinity: i64 = std.math.minInt(i64);

/// The same for a date (src/include/utils/date.h, DATEVAL_NOEND and DATEVAL_NOBEGIN), and for the months and the
/// days of an interval (timestamp.h, INTERVAL_IS_NOEND and INTERVAL_IS_NOBEGIN).
pub const day_infinity: i32 = std.math.maxInt(i32);
pub const day_negative_infinity: i32 = std.math.minInt(i32);

/// The bytes of an interval: 8 for the time, 4 for the days and 4 for the months (timestamp.c, `interval_send`).
pub const interval_bytes: usize = 16;

/// The Gregorian calendar. An era is 400 years, after which it repeats.
pub const months_per_year: i64 = 12;
pub const days_per_year: i64 = 365;
pub const days_of_months: [12]u8 = .{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
pub const february: u8 = 2;
pub const march: u8 = 3;
/// The months from March to December.
pub const months_from_march: i64 = 10;
pub const years_per_leap_day: i64 = 4;
pub const years_per_century: i64 = 100;
pub const years_per_era: i64 = 400;
pub const days_per_four_years: i64 = 1_461;
pub const days_per_century: i64 = 36_524;
pub const days_per_era: i64 = 146_097;
/// The days from 0000-03-01 to 1970-01-01.
pub const days_from_march_0000: i64 = 719_468;
/// From March on, five months have 153 days, and the lengths repeat after them. The last number rounds the
/// days of the months before a month in the way that gives 31, 30, 31, 30 and 31.
pub const months_per_span: i64 = 5;
pub const days_per_span: i64 = 153;
pub const span_rounding: i64 = 2;

/// A `numeric`: its header has four numbers of 16 bits. Then each digit of base 10,000 has one (numeric.c,
/// `numeric_send`).
pub const numeric_header_bytes: usize = 8;
pub const numeric_digit_bytes: usize = 2;
pub const numeric_base: u16 = 10_000;
/// The decimal digits in one digit of base 10,000.
pub const numeric_decimals: i32 = 4;
/// The signs, and the three values that are no number (numeric.c, NUMERIC_NEG and the ones after it).
pub const numeric_positive: u16 = 0x0000;
pub const numeric_negative: u16 = 0x4000;
pub const numeric_nan: u16 = 0xc000;
pub const numeric_infinity: u16 = 0xd000;
pub const numeric_negative_infinity: u16 = 0xf000;
/// The decimal digits of the largest coefficient.
pub const numeric_coefficient_digits: usize = 39;
pub const decimal_base: u8 = 10;

/// An `inet` and a `cidr`: a header of four bytes, then the address (network.c, `network_send`). The numbers of the
/// two families are PostgreSQL's own (src/include/utils/inet.h, PGSQL_AF_INET and PGSQL_AF_INET6).
pub const inet_family_ipv4: u8 = 2;
pub const inet_family_ipv6: u8 = 3;
pub const inet_header_bytes: usize = 4;
pub const inet_is_not_cidr: u8 = 0;

/// The byte before the text of a `jsonb` (jsonb.c, `jsonb_send`).
pub const jsonb_version: u8 = 1;

/// The two bytes behind the count of a vector's numbers. pgvector keeps them for later (src/vector.c, `vector_recv`).
pub const vector_unused: u16 = 0;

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
