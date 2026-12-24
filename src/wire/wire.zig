//! wire: the messages of PostgreSQL's protocol, versions 3.0 and 3.2, as bytes and as values
//! (docs/design.md §3). It reads what a server sends and writes what a client sends. It keeps no state,
//! and it does not know which message can follow which.
pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");

pub const frame = @import("frame.zig");
pub const Frame = frame.Frame;
pub const Tag = frame.Tag;
pub const Message = @import("message.zig").Message;

/// Messages that PostgreSQL sent, for the tests and for the fuzzer.
pub const fixtures = @import("fixtures.zig");
/// Changes that PostgreSQL decoded from its log.
pub const recorded_changes = @import("recorded_changes.zig");

pub const authentication = @import("authentication.zig");
pub const Bind = @import("bind.zig").Bind;
pub const bind_encoded = @import("bind.zig").bind_encoded;
pub const change = @import("change.zig");
pub const client = @import("client.zig");
pub const command_tag = @import("command_tag.zig");
pub const copy = @import("copy.zig");
pub const description = @import("description.zig");
pub const replication = @import("replication.zig");
pub const report = @import("report.zig");
pub const row = @import("row.zig");
pub const session = @import("session.zig");

test {
    _ = frame;
    _ = authentication;
    _ = @import("bind.zig");
    _ = change;
    _ = client;
    _ = command_tag;
    _ = copy;
    _ = description;
    _ = replication;
    _ = report;
    _ = row;
    _ = session;
    _ = @import("message.zig");
}
