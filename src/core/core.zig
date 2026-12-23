//! core: what more than one module needs (docs/design.md §3). It imports no other module.
pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");
pub const Address = @import("address.zig").Address;
pub const outcome = @import("outcome.zig");
pub const Cause = outcome.Cause;
pub const Outcome = outcome.Outcome;
pub const Position = @import("position.zig").Position;
pub const reader = @import("reader.zig");
pub const Reader = reader.Reader;
pub const Writer = @import("writer.zig").Writer;
pub const SqlState = @import("sql_state.zig").SqlState;

test {
    _ = constants;
    _ = @import("position.zig");
    _ = reader;
    _ = @import("writer.zig");
    _ = @import("sql_state.zig");
}
