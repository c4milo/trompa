//! Writes the messages of one request, as many at a time as the output has space for (docs/design.md §6).
//! It writes a statement whole or not at all, so the output holds the longest one (`statement_bytes`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const value = @import("value");
const wire = @import("wire");
const limits = @import("limits.zig");
const progress_module = @import("progress.zig");
const request_module = @import("request.zig");
const Parts = progress_module.Parts;
const Request = request_module.Request;
const Writer = core.Writer;

pub const Error = Writer.Error;

pub const WriteCursor = struct {
    /// The next thing to write.
    next: enum {
        begin,
        describe,
        sync_describe,
        /// Nothing, until the server has described each statement.
        wait,
        run,
        /// Asks for the columns of a load.
        check,
        copy,
        /// Nothing, until the server says what it does with a COPY.
        wait_copy,
        /// Nothing, because the program writes the data (`copy_writer.zig`).
        copying,
        copy_fail,
        sync,
        query,
        end,
    },
    part: u8 = 0,
    /// How many of BEGIN and of the savepoints are written.
    begun: u8 = 0,
    unprepared: Parts,
    /// Whether a commit must roll back, because a statement of its transaction did not run.
    rolls_back: bool = false,

    /// That of a request which is one statement, once it is whole.
    pub const at_end: WriteCursor = .{ .next = .end, .part = 1, .unprepared = .initEmpty() };

    pub fn init(request: *const Request, unprepared: Parts, rolls_back: bool) WriteCursor {
        assert(!rolls_back or request.kind == .commit);
        return .{ .next = if (request.begin_count() > 0) .begin else after_begins(request, unprepared), .unprepared = unprepared, .rolls_back = rolls_back };
    }

    fn after_begins(request: *const Request, unprepared: Parts) @FieldType(WriteCursor, "next") {
        return switch (request.kind) {
            .statements => if (request.copy() != null) .check else if (unprepared.count() > 0) .describe else .run,
            .script, .commit, .rollback, .rollback_to => .query,
            .probe => .sync,
        };
    }

    /// Writes until the request is whole, or until it waits for the server to describe its statements. When
    /// it fails, the output has no space for the next message, and a later call goes on from there.
    /// `is_sync_safe` says that the server drops no Sync of a COPY any more.
    pub fn write(self: *WriteCursor, writer: *Writer, request: *const Request, statements: []const value.Description, is_sync_safe: bool) Error!void {
        // Each pass writes a statement at least, or BEGIN, or a savepoint, or a Sync, or it is the last.
        for (0..limits.write_steps_max) |_| {
            switch (self.next) {
                .begin => {
                    try write_begin(writer, request.begin_at(self.begun));
                    self.begun += 1;
                    if (self.begun == request.begin_count()) self.next = after_begins(request, self.unprepared);
                },
                .describe => try self.write_next_description(writer, request, statements),
                .sync_describe => {
                    try wire.client.sync(writer);
                    self.next = .wait;
                },
                .run => {
                    try write_part(writer, &request.parts[self.part]);
                    self.part += 1;
                    if (self.part == request.parts.len) self.next = .sync;
                },
                .check => {
                    if (request.copy().?.check) |check| try write_check(writer, check);
                    self.next = .copy;
                },
                .copy => {
                    try write_copy(writer, request.copy().?.sql);
                    self.next = .wait_copy;
                },
                .copy_fail => {
                    try write_copy_failure(writer);
                    self.next = .end;
                },
                .sync => {
                    try wire.client.sync(writer);
                    self.next = .end;
                },
                .query => {
                    try write_query(writer, request, self.rolls_back);
                    self.next = .end;
                },
                .wait_copy, .copying => {
                    if (!is_sync_safe) return;
                    self.next = .sync;
                },
                .wait, .end => return,
            }
        }
        unreachable;
    }

    /// The server has described each statement.
    pub fn run(self: *WriteCursor) void {
        assert(self.next == .wait and self.part == 0);
        self.next = .run;
    }

    /// The server waits for the data of the COPY.
    pub fn answer_copy(self: *WriteCursor, answer: enum { copying, copy_fail }) void {
        assert(self.next == .wait_copy or (self.next == .copying and answer == .copy_fail));
        self.next = if (answer == .copying) .copying else .copy_fail;
    }

    /// The program ended its data, and the end and the Sync are in the output.
    pub fn finish_copy(self: *WriteCursor) void {
        assert(self.next == .copying);
        self.next = .end;
    }

    pub fn is_whole(self: *const WriteCursor) bool {
        return self.next == .end;
    }

    fn write_next_description(self: *WriteCursor, writer: *Writer, request: *const Request, statements: []const value.Description) Error!void {
        const part = self.unprepared.findFirstSet() orelse {
            self.next = .sync_describe;
            return;
        };
        const index = request.parts[part].statement.declared;
        try write_description(writer, index, &statements[index]);
        self.unprepared.unset(part);
    }
};

/// The name of each prepared statement, such as `s7`. A statement that runs needs one, so the program holds them all.
const names: [limits.statements_max][]const u8 = blk: {
    var made: [limits.statements_max][]const u8 = undefined;
    @setEvalBranchQuota(limits.statements_max * names_quota);
    for (&made, 0..) |*name, index| name.* = std.fmt.comptimePrint("s{d}", .{index});
    break :blk made;
};
const names_quota: u32 = 1_000;

/// Prepares a statement and asks for its types. The name can be in use when its types were wrong before,
/// or after the server lost the plan. So a Close goes first, which is no error for a name that is free.
fn write_description(writer: *Writer, index: u8, statement: *const value.Description) Error!void {
    const start = writer.index;
    errdefer writer.index = start;
    if (statement.named.len > 0) try write_unnamed(writer, statement.names_sql);
    try no_zero(wire.client.close_statement(writer, names[index]));
    try no_zero(wire.client.parse(writer, names[index], statement.sql, &.{}));
    try no_zero(wire.client.describe_statement(writer, names[index]));
}

fn write_part(writer: *Writer, part: *const request_module.Part) Error!void {
    const start = writer.index;
    errdefer writer.index = start;
    switch (part.statement) {
        .declared => |index| try write_bind(writer, names[index], &part.parameters),
        .dynamic => |dynamic| {
            try no_zero(wire.client.parse(writer, "", dynamic.sql, dynamic.type_ids));
            try no_zero(wire.client.describe_statement(writer, ""));
            try write_bind(writer, "", &part.parameters);
        },
        .copy => unreachable,
    }
    try wire.client.execute(writer);
}

/// Writes all that a request of one prepared statement needs. After an error, the caller drops the writer.
pub fn write_alone(writer: *Writer, part: *const request_module.Part) Error!void {
    try write_bind(writer, names[part.statement.declared], &part.parameters);
    try wire.client.execute_and_sync(writer);
}

/// BEGIN goes through the extended protocol. After an error there, the server drops the statements that
/// follow. In a query of its own, BEGIN could fail and the statements would then commit one by one.
fn write_begin(writer: *Writer, sql: []const u8) Error!void {
    const start = writer.index;
    errdefer writer.index = start;
    try no_zero(wire.client.parse(writer, "", sql, &.{}));
    try write_bind(writer, "", &.{});
    try wire.client.execute(writer);
}

fn write_check(writer: *Writer, check: *const value.Description) Error!void {
    const start = writer.index;
    errdefer writer.index = start;
    if (check.named.len > 0) try write_unnamed(writer, check.names_sql);
    try write_unnamed(writer, check.sql);
}

/// Asks what a query gives, without a name for it. It never runs. After an error, the caller drops what this wrote.
fn write_unnamed(writer: *Writer, sql: []const u8) Error!void {
    try no_zero(wire.client.parse(writer, "", sql, &.{}));
    try no_zero(wire.client.describe_statement(writer, ""));
}

/// The Flush brings the server's answer. A Sync here could be dropped, or not (docs/design.md §6, rule 15).
fn write_copy(writer: *Writer, sql: []const u8) Error!void {
    const start = writer.index;
    errdefer writer.index = start;
    try no_zero(wire.client.parse(writer, "", sql, &.{}));
    try write_bind(writer, "", &.{});
    try wire.client.execute(writer);
    try wire.client.flush(writer);
}

fn write_copy_failure(writer: *Writer) Error!void {
    const start = writer.index;
    errdefer writer.index = start;
    try no_zero(wire.client.copy_fail(writer, "trompa stopped the COPY"));
    try wire.client.sync(writer);
}

fn write_bind(writer: *Writer, statement: []const u8, parameters: *const request_module.Parameters) Error!void {
    try no_zero(wire.bind_encoded(writer, statement, parameters.bytes, parameters.count));
}

fn write_query(writer: *Writer, request: *const Request, rolls_back: bool) Error!void {
    const sql = switch (request.kind) {
        .script, .rollback_to => request.script,
        .commit => if (rolls_back) "ROLLBACK" else "COMMIT",
        .rollback => "ROLLBACK",
        .statements, .probe => unreachable,
    };
    try no_zero(wire.client.query(writer, sql));
}

/// The SQL of a request holds no zero byte (`Request`), so the one failure is a lack of space.
fn no_zero(result: anytype) Error!@typeInfo(@TypeOf(result)).error_union.payload {
    return result catch |err| switch (err) {
        error.NoSpaceLeft => error.NoSpaceLeft,
        error.ZeroByteInText => unreachable,
    };
}

// Tests.

const testing = std.testing;

const tested_statements = [_]value.Description{
    value.Statement("SELECT 1", struct {}, struct {}).description,
    value.Statement("SELECT 2", struct {}, struct {}).description,
    value.Statement("SELECT 3", struct {}, struct { mood: value.Binary("mood") }).description,
};

/// All but the first.
const tested_unprepared = [_]usize{ 1, tested_statements.len - 1 };

const int8_id: u32 = 20;

const tested: Request = .{
    .kind = .statements,
    .begin = "BEGIN",
    .savepoints = &.{ "SAVEPOINT trompa_1", "SAVEPOINT trompa_2" },
    .is_in_transaction = true,
    .parts = &.{
        .{ .statement = .{ .declared = 0 } },
        .{ .statement = .{ .declared = 1 } },
        .{ .statement = .{ .declared = tested_statements.len - 1 } },
        .{ .statement = .{ .dynamic = .{ .sql = "SELECT $1", .type_ids = &.{int8_id} } }, .parameters = .{ .count = 1, .bytes = "\x00\x00\x00\x01x" } },
    },
};

/// Writes `tested` into outputs of `size` bytes, one after the other, and returns all that they held.
fn write_in_pieces(whole: []u8, size: usize) ![]const u8 {
    var unprepared: Parts = .empty;
    for (tested_unprepared) |part| unprepared.set(part);
    var cursor: WriteCursor = .init(&tested, unprepared, false);
    var written: usize = 0;
    for (0..limits.write_steps_max) |_| {
        var writer = Writer.init(whole[written..][0..size]);
        cursor.write(&writer, &tested, &tested_statements, false) catch try testing.expect(writer.index > 0);
        written += writer.index;
        if (cursor.is_whole()) return whole[0..written];
        if (cursor.next == .wait) cursor.run();
    }
    return error.TooManyPieces;
}

test "a request is the same however little the output holds, and the server describes a statement first" {
    var expected_buffer: [1024]u8 = undefined;
    const expected = try write_in_pieces(&expected_buffer, 512);
    var tags: [32]u8 = undefined;
    var count: usize = 0;
    var at: usize = 0;
    while (at < expected.len) : (count += 1) {
        tags[count] = expected[at];
        at += 1 + std.mem.readInt(u32, expected[at + 1 ..][0..4], .big);
    }
    // BEGIN and the savepoints, then the statements that are not prepared, with the types that the second one names,
    // then each statement.
    try testing.expectEqualStrings("PBE" ** 3 ++ "CPD" ++ "PDCPD" ++ "S" ++ "BE" ++ "BE" ++ "BE" ++ "PDBE" ++ "S", tags[0..count]);
    // The longest step is the statement that names a type.
    const longest = 77;
    for (longest..expected.len) |size| {
        var buffer: [1024]u8 = undefined;
        try testing.expectEqualSlices(u8, expected, try write_in_pieces(&buffer, size));
    }
}
