//! The tests of `trompa_rotor`: a pool on a rotor loop, against simulated servers on the loopback. The build makes
//! one program for each backend of rotor.
test {
    _ = @import("client_test.zig");
    _ = @import("client_replica_test.zig");
    _ = @import("client_replicate_test.zig");
    _ = @import("driver_connect_test.zig");
    _ = @import("driver_loop_test.zig");
    _ = @import("driver_names_test.zig");
    _ = @import("driver_receive_test.zig");
    _ = @import("driver_request_test.zig");
    _ = @import("driver_send_test.zig");
    _ = @import("polled_queries_test.zig");
    _ = @import("schema_versions_test.zig");
    _ = @import("attached_client_test.zig");
    _ = @import("attached_driver_test.zig");
}
