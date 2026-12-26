//! trompa_rotor: runs trompa on a rotor loop (docs/design.md §4). A program uses `Client`. It is the one part of trompa
//! that opens a socket, reads a clock or reads a file.
//!
//! This file exports names and no files. A test lists each name, so a new one is on purpose.
const std = @import("std");
const trompa = @import("trompa");
const client = @import("client.zig");
const driver = @import("driver.zig");
const polled_queries = @import("polled_queries.zig");
const schema_versions = @import("schema_versions.zig");
const attached_loop = @import("attached_loop.zig");

pub const Client = client.Client;
pub const ClientWithTag = client.ClientWithTag;
pub const ClientOptions = client.ClientOptions;
pub const InitOptions = client.InitOptions;
pub const AttachedInitOptions = client.AttachedInitOptions;
pub const NameServer = client.NameServer;
pub const RequestOptions = client.RequestOptions;
pub const BeginOptions = client.BeginOptions;
pub const CopyOptions = client.CopyOptions;
pub const MakeSlotOptions = client.MakeSlotOptions;
pub const TokenOptions = client.TokenOptions;
pub const InitError = client.InitError;
pub const WaitError = client.WaitError;

pub const PolledQueries = polled_queries.PolledQueries;
pub const PolledError = polled_queries.PolledError;
pub const PolledEvent = polled_queries.PolledEvent;
pub const Page = polled_queries.Page;

pub const SchemaVersions = schema_versions.SchemaVersions;
pub const SchemaVersionsOptions = schema_versions.SchemaVersionsOptions;
pub const SchemaGoal = schema_versions.SchemaGoal;
pub const SchemaResult = schema_versions.SchemaResult;
pub const SchemaError = schema_versions.SchemaError;
pub const SchemaRunError = schema_versions.SchemaRunError;

// What the client is made of. A program that gives the time and the names itself uses it with a `trompa.Pool`.
pub const Driver = driver.Driver;
pub const DriverOptions = driver.DriverOptions;

// Where an attached client or a driver of the kind `.attached` runs.
pub const ReactorKind = attached_loop.Kind;
pub const AttachedPlace = attached_loop.AttachedPlace;

comptime {
    // This runs the comptime block of `trompa`, which the C of stdx needs.
    _ = trompa;
}

test "the root exports each name of docs/design.md §4, and nothing else" {
    const expected = [_][]const u8{ "Client", "ClientWithTag", "ClientOptions", "InitOptions", "AttachedInitOptions", "NameServer", "RequestOptions", "BeginOptions", "CopyOptions", "MakeSlotOptions", "TokenOptions", "InitError", "WaitError", "PolledQueries", "PolledError", "PolledEvent", "Page", "SchemaVersions", "SchemaVersionsOptions", "SchemaGoal", "SchemaResult", "SchemaError", "SchemaRunError", "Driver", "DriverOptions", "ReactorKind", "AttachedPlace" };
    const declarations = @typeInfo(@This()).@"struct".decls;
    try std.testing.expectEqual(expected.len, declarations.len);
    inline for (declarations, expected) |declaration, name| try std.testing.expectEqualStrings(name, declaration.name);
}

test {
    _ = client;
    _ = driver;
    _ = polled_queries;
    _ = schema_versions;
}
