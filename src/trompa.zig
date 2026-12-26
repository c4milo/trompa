//! trompa: a PostgreSQL client that owns no socket, clock, thread or allocator (docs/design.md §1).
//!
//! This file exports names and no files. A test lists each name, so a new one is on purpose.
const std = @import("std");
const connection = @import("connection");
const core = @import("core");
const pool = @import("pool");
const scram = @import("scram");
const tls_module = @import("tls");
const value = @import("value");

pub const Cause = core.Cause;
pub const Outcome = core.Outcome;
pub const ServerError = connection.ServerError;
pub const SqlState = core.SqlState;

pub const Statement = value.Statement;
pub const Load = value.Load;
pub const Notify = value.Notify;
pub const Replicated = value.Replicated;
pub const MaybeUnchanged = value.MaybeUnchanged;
pub const Value = value.Value;
pub const Array = value.Array;
pub const Binary = value.Binary;
pub const Bytes = value.Bytes;
pub const CalendarDay = value.CalendarDay;
pub const Date = value.Date;
pub const HalfVector = value.HalfVector;
pub const Hstore = value.Hstore;
pub const Inet = value.Inet;
pub const Interval = value.Interval;
pub const Json = value.Json;
pub const Jsonb = value.Jsonb;
pub const LocalTimestamp = value.LocalTimestamp;
pub const Multirange = value.Multirange;
pub const Numeric = value.Numeric;
pub const Range = value.Range;
pub const Time = value.Time;
pub const Timestamp = value.Timestamp;
pub const Uuid = value.Uuid;
pub const Vector = value.Vector;

// What a type of the program's own reads and writes its bytes with (docs/design.md §11, "Types that a database made").
pub const BinaryReader = core.Reader;
pub const BinaryWriter = core.Writer;
pub const ReadError = value.ReadError;
pub const WriteError = value.WriteError;

pub const Pool = pool.Pool;
pub const PoolOptions = pool.Options;
pub const Config = pool.Config;
pub const ConnectionUrl = pool.ConnectionUrl;
pub const Endpoint = pool.Endpoint;
pub const UnixSocket = pool.UnixSocket;
pub const SessionSetting = pool.SessionSetting;
pub const Address = pool.Address;
pub const Auth = pool.Auth;
pub const TokenForm = pool.TokenForm;
pub const Tls = pool.Tls;
pub const InitError = pool.InitError;
pub const ClientCertificate = pool.ClientCertificate;
pub const CertificateError = pool.CertificateError;
pub const PasswordError = pool.PasswordError;
pub const TokenError = pool.TokenError;

/// What a program needs to name the servers that it trusts (docs/design.md §10).
pub const tls = struct {
    pub const Anchor = tls_module.Anchor;
    pub const Pin = tls_module.Pin;
    pub const Profile = tls_module.Profile;
    pub const read_anchors = tls_module.read_anchors;
};

/// What a server stores for a password, for a program that makes roles (docs/design.md §10).
pub const stored_password = struct {
    pub const Salt = scram.stored_password.Salt;
    pub const Options = scram.stored_password.Options;
    pub const Error = scram.stored_password.Error;
    pub const text_bytes_max = scram.stored_password.text_bytes_max;
    pub const write = scram.stored_password.write;
};

pub const RequestOptions = pool.RequestOptions;
pub const BeginOptions = pool.BeginOptions;
pub const CopyOptions = pool.CopyOptions;
pub const ListenOptions = pool.ListenOptions;
pub const ReplicateOptions = pool.ReplicateOptions;
pub const MakeSlotOptions = pool.MakeSlotOptions;
pub const Flow = pool.Flow;
pub const Position = pool.Position;
pub const ServerRole = pool.ServerRole;
pub const SubmitError = pool.SubmitError;
pub const CommitError = pool.CommitError;
pub const ListenError = pool.ListenError;
pub const ReplicateError = pool.ReplicateError;
pub const Handle = pool.Handle;
pub const Transaction = pool.Transaction;
pub const Event = pool.Event;
pub const Done = pool.Done;
pub const Failure = pool.Failure;
pub const Span = pool.Span;
pub const LogEntry = pool.LogEntry;
pub const EndCause = pool.EndCause;
pub const Severity = connection.Severity;
pub const Rows = pool.Rows;
pub const RowsError = pool.RowsError;
pub const CopyWriter = pool.CopyWriter;
pub const CopyWriterError = pool.CopyWriterError;
pub const CopyReader = pool.CopyReader;
pub const Notification = pool.Notification;
pub const Change = pool.Change;
pub const ChangeError = pool.ChangeError;
pub const SlotMade = pool.SlotMade;
pub const Status = pool.Status;
pub const ReplicaStatus = pool.ReplicaStatus;
pub const ReplicationStatus = pool.ReplicationStatus;
pub const ConnectCause = pool.ConnectCause;
pub const ConnectFailure = pool.ConnectFailure;

// What a driver needs. A program that uses `trompa_rotor` needs none of it.
pub const Now = pool.Now;
pub const Operation = pool.Operation;
pub const OperationId = pool.OperationId;
pub const Result = pool.Result;

comptime {
    // This runs the comptime block of each, whatever the program uses.
    _ = tls_module;
    _ = value;
}

test "the root exports each name of docs/design.md §4 that a step has built, and nothing else" {
    const expected = [_][]const u8{
        "Cause", "Outcome", "ServerError", "SqlState", "Statement", "Load", "Notify", "Replicated", "MaybeUnchanged", "Value", "Array", "Binary", "Bytes", "CalendarDay", "Date", "HalfVector", "Hstore", "Inet", "Interval", "Json", "Jsonb", "LocalTimestamp", "Multirange", "Numeric", "Range", "Time", "Timestamp", "Uuid", "Vector", "BinaryReader", "BinaryWriter", "ReadError", "WriteError", "Pool", "PoolOptions", "Config", "ConnectionUrl", "Endpoint", "UnixSocket", "SessionSetting", "Address", "Auth", "TokenForm", "Tls", "InitError", "ClientCertificate", "CertificateError", "PasswordError", "TokenError", "tls", "stored_password", "RequestOptions", "BeginOptions", "CopyOptions", "ListenOptions", "ReplicateOptions", "MakeSlotOptions", "Flow", "Position", "ServerRole", "SubmitError", "CommitError", "ListenError", "ReplicateError", "Handle", "Transaction", "Event", "Done", "Failure", "Span", "LogEntry", "EndCause", "Severity", "Rows", "RowsError", "CopyWriter", "CopyWriterError", "CopyReader", "Notification", "Change", "ChangeError", "SlotMade", "Status", "ReplicaStatus", "ReplicationStatus", "ConnectCause", "ConnectFailure", "Now", "Operation", "OperationId", "Result",
    };
    const declarations = @typeInfo(@This()).@"struct".decls;
    try std.testing.expectEqual(expected.len, declarations.len);
    inline for (declarations, expected) |declaration, name| {
        try std.testing.expectEqualStrings(name, declaration.name);
    }
    // The functions that check them are for the pool alone.
    try std.testing.expectEqual(0, @typeInfo(PoolOptions).@"struct".decls.len);
}
