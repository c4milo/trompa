//! The bounds of the driver (docs/design.md §12).

/// The addresses of one family that the driver keeps for a name. It is what the pool takes in all, so a name with
/// one family alone loses none.
pub const family_addresses_max: usize = 16;
