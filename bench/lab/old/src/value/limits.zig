//! The bounds of a statement and of its values (docs/design.md §12). `Statement` checks the first two when a program
//! compiles.

/// The most parameters of a statement. The protocol allows 65,535.
pub const parameters_max: usize = 64;

/// The most columns of a statement. PostgreSQL allows 1,664 in a result.
pub const columns_max: usize = 64;

/// The most digits after the decimal point of a `numeric`. It is PostgreSQL's own limit (numeric.c,
/// NUMERIC_DSCALE_MAX).
pub const numeric_scale_max: u16 = 0x3fff;

/// The digits of base 10,000 that an `i128` can fill. It has 39 decimal digits at most. The first digit holds one of
/// them or more, and each later one holds four.
pub const numeric_digits_max: usize = 11;
