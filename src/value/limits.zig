//! The bounds of a statement (docs/design.md §12). `Statement` checks them when a program compiles.

/// The most parameters of a statement. The protocol allows 65,535.
pub const parameters_max: usize = 64;

/// The most columns of a statement. PostgreSQL allows 1,664 in a result.
pub const columns_max: usize = 64;
