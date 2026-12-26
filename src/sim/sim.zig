//! sim: a PostgreSQL server that answers from a script, for the tests alone (docs/design.md §13). It has
//! no socket and no clock, so one seed gives the same bytes on each run.
pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");

pub const certificates = @import("certificates.zig");
pub const client_message = @import("client_message.zig");
pub const random = @import("random.zig");
pub const replication_log = @import("replication_log.zig");
pub const snapshot_name = @import("server_replication.zig").snapshot_name;
pub const script = @import("script.zig");
pub const server_message = @import("server_message.zig");
pub const server = @import("server.zig");
pub const server_copy = @import("server_copy.zig");
pub const server_login = @import("server_login.zig");
pub const server_replication = @import("server_replication.zig");
pub const server_token = @import("server_token.zig");
pub const session = @import("session.zig");
pub const stream = @import("stream.zig");
pub const tls_server = @import("tls_server.zig");
pub const Answer = script.Answer;
pub const Database = script.Database;
pub const Server = server.Server;
pub const Session = session.Session;
pub const Stream = stream.Stream;
pub const TlsServer = tls_server.TlsServer;

comptime {
    // This runs the comptime block of stdx's module, which defines the hook that its C calls.
    _ = @import("stdx").crypto;
}

test {
    _ = @import("change_message.zig");
    _ = replication_log;
    _ = server_replication;
    _ = client_message;
    _ = server_message;
    _ = server;
    _ = server_copy;
    _ = @import("server_listen.zig");
    _ = server_login;
    _ = server_token;
    _ = stream;
    _ = @import("server_run.zig");
    _ = @import("server_recording_test.zig");
    _ = @import("server_test.zig");
}
