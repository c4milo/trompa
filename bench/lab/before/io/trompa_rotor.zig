//! trompa_rotor: runs trompa on a rotor loop (docs/design.md §4). A program uses `Client`. It is the one part of trompa
//! that opens a socket, reads a clock or reads a file.
//!
//! This file exports names and no files. A test lists each name, so a new one is on purpose.
const std = @import("std");
const trompa = @import("trompa");
const client = @import("client.zig");
const driver = @import("driver.zig");

pub const Client = client.Client;
pub const ClientWithTag = client.ClientWithTag;
pub const InitOptions = client.InitOptions;
pub const NameServer = client.NameServer;
pub const RequestOptions = client.RequestOptions;
pub const BeginOptions = client.BeginOptions;
pub const CopyOptions = client.CopyOptions;
pub const TokenOptions = client.TokenOptions;
pub const InitError = client.InitError;
pub const WaitError = client.WaitError;

// What the client is made of. A program that gives the time and the names itself uses it with a `trompa.Pool`.
pub const Driver = driver.Driver;
pub const DriverOptions = driver.DriverOptions;

comptime {
    // This runs the comptime block of `trompa`, which the C of stdx needs.
    _ = trompa;
}

test "the root exports each name of docs/design.md §4, and nothing else" {
    const expected = [_][]const u8{ "Client", "ClientWithTag", "InitOptions", "NameServer", "RequestOptions", "BeginOptions", "CopyOptions", "TokenOptions", "InitError", "WaitError", "Driver", "DriverOptions" };
    const declarations = @typeInfo(@This()).@"struct".decls;
    try std.testing.expectEqual(expected.len, declarations.len);
    inline for (declarations, expected) |declaration, name| try std.testing.expectEqualStrings(name, declaration.name);
}

test {
    _ = client;
    _ = driver;
}
