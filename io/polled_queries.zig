//! Queries that waiting code asks for, and polls for their end (docs/design.md §4, "Queries to poll"). A program whose
//! functions wait on an event loop, as state machines do, keeps one of these where such a function waits.
//!
//! The token of the request is the address of its `Pending`, so a query stays where it is from its first poll to its end.
const std = @import("std");
const assert = std.debug.assert;
const trompa = @import("trompa");
const RequestOptions = @import("client.zig").RequestOptions;
const limits = @import("limits.zig");

/// Why a query gave no result, beside what the program's own rules say.
pub const PolledError = trompa.SubmitError || trompa.RowsError || error{
    /// `wait_stop` was called. The query may have run.
    Stopped,
    /// A query of one row gave a second one. A change of it has committed.
    SecondRow,
};

/// What an event was for.
pub const PolledEvent = union(enum) {
    /// The query of this token has ended, and its next poll gives the result.
    ended: u64,
    /// A query took the event, and goes on.
    taken,
    /// The event belongs to no polled query.
    other,
};

/// What a page holds. `is_more` says that the server had a row after the last one.
pub const Page = struct { count: usize, is_more: bool };

/// The queries of `Client`, a client of trompa. `Rules` says what a program calls the failures of a query:
///
/// - `Error`, an error set.
/// - `fn error_of(*const trompa.Failure) Error`. The texts of the failure are valid in the call alone.
/// - `fn warning_error_of(*const trompa.ServerError) ?Error`, for a commit with a warning (docs/design.md §7), which can
///   say that no standby has it. Null for a query that succeeded all the same.
pub fn PolledQueries(comptime Client: type, comptime Rules: type) type {
    return struct {
        pub const Error = PolledError || Rules.Error;
        const Shared = Pending(Rules, Error);

        /// Takes an event of the client. The tokens of the program's own requests are under `own_tokens_max`.
        pub fn take(event: *const trompa.Event) PolledEvent {
            if (event.token < limits.own_tokens_max) return .other;
            const pending: *Shared = @ptrFromInt(event.token);
            return if (pending.take(event)) .{ .ended = pending.wake_token } else .taken;
        }

        /// A statement that gives one row, or none. `record_of` copies what the program keeps of the row, whose slices are
        /// valid in the call alone.
        pub fn One(comptime S: type, comptime Record: type, comptime record_of: fn (*const S.Row) Error!Record) type {
            return Single(Client, Shared, null, S, Record, record_of);
        }

        /// The same, in one transaction and one round trip with a statement `First` before it, such as a lock. The rows of
        /// `First` are dropped.
        pub fn OneAfter(comptime First: type, comptime S: type, comptime Record: type, comptime record_of: fn (*const S.Row) Error!Record) type {
            return Single(Client, Shared, First, S, Record, record_of);
        }

        /// A statement that gives rows, as many as a slice of the program holds. The program asks the server for one more
        /// row than that, and then `Page.is_more` says whether there is another page.
        pub fn Many(comptime S: type, comptime Record: type, comptime record_of: fn (*const S.Row) Error!Record) type {
            return Several(Client, Shared, S, Record, record_of);
        }
    };
}

/// The part of a query that does not know its statement.
fn Pending(comptime Rules: type, comptime Error: type) type {
    return struct {
        const Self = @This();

        wake_token: u64,
        take_rows: *const fn (self: *Self, rows: *trompa.Rows) Error!void,
        handle: trompa.Handle = .none,
        phase: enum { new, running, ended } = .new,
        failure: ?Error = null,

        /// Whether the event was the last one.
        fn take(self: *Self, event: *const trompa.Event) bool {
            assert(self.phase == .running and self.handle == event.handle);
            return take_event(Rules, self, event);
        }

        /// The first reason stays.
        fn fail(self: *Self, err: Error) void {
            self.failure = self.failure orelse err;
        }

        fn end(self: *Self) void {
            self.phase = .ended;
        }
    };
}

fn take_event(comptime Rules: type, pending: anytype, event: *const trompa.Event) bool {
    switch (event.kind) {
        .rows => |rows| {
            pending.take_rows(pending, rows) catch |err| pending.fail(err);
            return false;
        },
        .done => |done| if (done.warning) |warning| {
            if (Rules.warning_error_of(warning)) |err| pending.fail(err);
        },
        .failed => |*failure| pending.fail(Rules.error_of(failure)),
        // They are events of a COPY, of a channel, of a replication and of no request.
        .copy_writable, .copy_data, .listening, .notification, .replicating, .slot_made, .change, .credential_wanted => unreachable,
    }
    pending.end();
    return true;
}

fn begin(pending: anytype, submitted: trompa.SubmitError!trompa.Handle) void {
    if (submitted) |handle| {
        pending.handle = handle;
        pending.phase = .running;
    } else |err| {
        pending.fail(err);
        pending.end();
    }
}

fn stop(pending: anytype, client: anytype) void {
    switch (pending.phase) {
        .new => pending.end(),
        // False says that the final event waits for the program.
        .running => _ = client.cancel(pending.handle),
        .ended => return,
    }
    pending.fail(error.Stopped);
}

/// The request of a query. The program's token wakes it, and the client's own is the address of `pending`.
fn at_address(request: *const RequestOptions, pending: anytype) RequestOptions {
    var result = request.*;
    result.token = @intFromPtr(pending);
    assert(result.token >= limits.own_tokens_max);
    // The rows go into the query as they come.
    result.flow = .automatic;
    return result;
}

fn Single(comptime Client: type, comptime Shared: type, comptime First: ?type, comptime S: type, comptime Record: type, comptime record_of: anytype) type {
    const Error = ErrorOf(record_of);
    return struct {
        const Self = @This();
        pub const WaitResult = Error!?Record;
        const FirstParameters = if (First) |Statement| Statement.Parameters else void;

        /// For trompa alone.
        internal: struct {
            pending: Shared,
            client: *Client,
            request: RequestOptions,
            first: FirstParameters,
            parameters: S.Parameters,
            record: ?Record = null,
        },

        /// `request.token` is what `take` gives back at the end. The slices of the parameters are valid until the first poll.
        /// A query of `OneAfter` has the parameters of `First` before its own.
        pub const init = if (First == null) init_alone else init_after;

        fn init_alone(client: *Client, parameters: S.Parameters, request: RequestOptions) Self {
            return init_with(client, {}, parameters, request);
        }

        fn init_after(client: *Client, first: FirstParameters, parameters: S.Parameters, request: RequestOptions) Self {
            return init_with(client, first, parameters, request);
        }

        fn init_with(client: *Client, first: FirstParameters, parameters: S.Parameters, request: RequestOptions) Self {
            return .{ .internal = .{ .pending = .{ .wake_token = request.token, .take_rows = take_rows }, .client = client, .request = request, .first = first, .parameters = parameters } };
        }

        /// The first call submits the query. Null until it has ended. The query does not move after this.
        pub fn wait_poll(self: *Self) ?WaitResult {
            const internal = &self.internal;
            if (internal.pending.phase == .new) submit_single(First, S, internal);
            return if (internal.pending.phase == .ended) internal.pending.failure orelse internal.record else null;
        }

        /// Ends the query early. The program polls it until it has ended.
        pub fn wait_stop(self: *Self) void {
            stop(&self.internal.pending, self.internal.client);
        }

        fn take_rows(pending: *Shared, rows: *trompa.Rows) Error!void {
            const internal: *@FieldType(Self, "internal") = @alignCast(@fieldParentPtr("pending", pending));
            const is_of_first = First != null and rows.part == 0;
            if (!is_of_first) return keep_row(S, record_of, &internal.record, rows);
        }
    };
}

fn submit_single(comptime First: ?type, comptime S: type, internal: anytype) void {
    const request = at_address(&internal.request, &internal.pending);
    begin(&internal.pending, if (First) |Statement|
        internal.client.submit_batch(.{ .{ Statement, internal.first }, .{ S, internal.parameters } }, request)
    else
        internal.client.submit(S, internal.parameters, request));
}

fn keep_row(comptime S: type, comptime record_of: anytype, record: anytype, rows: *trompa.Rows) ErrorOf(record_of)!void {
    while (try rows.next(S)) |row| {
        if (record.* != null) return error.SecondRow;
        record.* = try record_of(&row);
    }
}

fn Several(comptime Client: type, comptime Shared: type, comptime S: type, comptime Record: type, comptime record_of: anytype) type {
    const Error = ErrorOf(record_of);
    return struct {
        const Self = @This();
        pub const WaitResult = Error!Page;

        /// For trompa alone.
        internal: struct {
            pending: Shared,
            client: *Client,
            request: RequestOptions,
            parameters: S.Parameters,
            records: []Record,
            page: Page = .{ .count = 0, .is_more = false },
        },

        /// As that of `One`. `records` is the query's until it has ended.
        pub fn init(client: *Client, parameters: S.Parameters, request: RequestOptions, records: []Record) Self {
            return .{ .internal = .{ .pending = .{ .wake_token = request.token, .take_rows = take_rows }, .client = client, .request = request, .parameters = parameters, .records = records } };
        }

        /// The first call submits the query. Null until it has ended. The query does not move after this.
        pub fn wait_poll(self: *Self) ?WaitResult {
            const internal = &self.internal;
            if (internal.pending.phase == .new) begin(&internal.pending, internal.client.submit(S, internal.parameters, at_address(&internal.request, &internal.pending)));
            return if (internal.pending.phase == .ended) internal.pending.failure orelse internal.page else null;
        }

        /// Ends the query early. The program polls it until it has ended.
        pub fn wait_stop(self: *Self) void {
            stop(&self.internal.pending, self.internal.client);
        }

        fn take_rows(pending: *Shared, rows: *trompa.Rows) Error!void {
            const internal: *@FieldType(Self, "internal") = @alignCast(@fieldParentPtr("pending", pending));
            return keep_page(S, record_of, internal.records, &internal.page, rows);
        }
    };
}

fn keep_page(comptime S: type, comptime record_of: anytype, records: anytype, page: *Page, rows: *trompa.Rows) ErrorOf(record_of)!void {
    while (try rows.next(S)) |row| {
        page.is_more = page.count == records.len;
        if (page.is_more) return;
        records[page.count] = try record_of(&row);
        page.count += 1;
    }
}

/// The errors of a query, which its `record_of` can give too.
fn ErrorOf(comptime record_of: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(record_of)).@"fn".return_type.?).error_union.error_set;
}
