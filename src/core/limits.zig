//! The bounds that more than one module holds (docs/design.md §12).
const std = @import("std");

/// The longest value that a length can count: an Int32. PostgreSQL's own values end at 1 GiB.
pub const value_bytes_max: usize = std.math.maxInt(i32);
