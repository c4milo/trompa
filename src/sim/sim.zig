//! sim: a PostgreSQL server that answers from a script, for the tests alone (docs/design.md §13). It has
//! no socket and no clock, so one seed gives the same bytes on each run.
pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");

pub const client_message = @import("client_message.zig");
pub const script = @import("script.zig");
pub const server_message = @import("server_message.zig");
pub const server = @import("server.zig");
pub const stream = @import("stream.zig");
pub const Answer = script.Answer;
pub const Database = script.Database;
pub const Server = server.Server;
pub const Stream = stream.Stream;

test {
    _ = client_message;
    _ = server_message;
    _ = server;
    _ = stream;
    _ = @import("server_run.zig");
    _ = @import("server_recording_test.zig");
}
