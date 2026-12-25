//! The transactions of a random program, and those inside them.
const std = @import("std");
const testing = std.testing;
const pool_module = @import("pool");
const sim = @import("sim");
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const random_program = @import("random_program.zig");
const Action = random_program.Action;
const Program = random_program.Program;
const Request = @import("ledger.zig").Request;
const RequestOptions = pool_module.RequestOptions;

const never = sim.session.never;

/// Does the action, when there is a transaction for it.
pub fn act(program: *Program, action: Action) !void {
    if (action == .begin) return begin(program);
    if (action == .end_failed) return end_failed(program);
    const open = draw_open(program) orelse return;
    const innermost = program.ledger.innermost_of(open);
    switch (action) {
        .begin_in => try begin_in(program, innermost),
        .statement => try submit_in(program, innermost),
        .commit => try end(program, innermost, true),
        .rollback => try end(program, open, false),
        .abandon => abandon(program, open),
        else => unreachable,
    }
}

/// Ends a transaction in which something failed. A commit works on the innermost one alone.
fn end_failed(program: *Program) !void {
    const transaction = program.ledger.failed_open() orelse return;
    const is_innermost = program.ledger.innermost_of(transaction) == transaction;
    try end(program, transaction, is_innermost and program.draw.flip());
}

fn begin(program: *Program) !void {
    if (program.ledger.transactions_count == program.ledger.transactions.len) return;
    const deadline_ns = program.now() + program.draw_wait(limits.wait_ns_max);
    const is_read_only = program.draw.once_in(constants.some);
    const begin_options: pool_module.BeginOptions = .{ .deadline_ns = deadline_ns, .is_read_only = is_read_only, .server = program.draw_server(), .after = program.draw_position() };
    const id = program.pool.begin(&begin_options, program.now()) catch |err| return program.expect_refusal(err);
    program.ledger.add_transaction(&.{ .id = id, .stops_at_ns = deadline_ns, .after = begin_options.after });
}

fn begin_in(program: *Program, parent: usize) !void {
    if (program.ledger.transactions_count == program.ledger.transactions.len) return;
    const around = &program.ledger.transactions[parent];
    const id = program.pool.begin_in(around.id, program.now()) catch |err| {
        return if (err == error.NestedTooDeep) testing.expectEqual(pool_module.limits.nested_transactions_max, program.ledger.depth_of(parent)) else program.expect_refusal(err);
    };
    // It has no deadline of its own.
    program.ledger.add_transaction(&.{ .id = id, .parent = parent, .stops_at_ns = never, .after = around.after });
}

/// The place of a transaction that the program has not ended, and that has none open inside.
pub fn draw_innermost(program: *Program) ?usize {
    return program.ledger.innermost_of(draw_open(program) orelse return null);
}

/// The place of a transaction that the program has not ended.
pub fn draw_open(program: *Program) ?usize {
    const count = program.ledger.transactions_count;
    if (count == 0) return null;
    const first = program.draw.below(count);
    for (0..count) |offset| {
        const index = (first + offset) % count;
        if (program.ledger.transactions[index].state == .open) return index;
    }
    return null;
}

fn submit_in(program: *Program, transaction: usize) !void {
    if (!program.ledger.has_space()) return;
    const id = program.ledger.transactions[transaction].id;
    const options = program.draw_options();
    var request = program.new_request(&options);
    request.transaction = transaction;
    request.after = program.ledger.transactions[transaction].after;
    request.wants_position = false;
    request.handle = submit_statement(program, id, &request, &options) catch |err| return program.expect_refusal(err);
    program.ledger.add(&request);
}

fn submit_statement(program: *Program, id: pool_module.Transaction, request: *Request, options: *const RequestOptions) !pool_module.Handle {
    const write = program.draw_write() orelse {
        if (program.draw_read(request) == .place) return program.pool.submit_in(id, fixtures.SelectPlace, .{}, options, program.now());
        return program.pool.submit_in(id, fixtures.Select, .{}, options, program.now());
    };
    request.add_write(write);
    switch (write) {
        inline 0...fixtures.writes_count - 1 => |index| return program.pool.submit_in(id, fixtures.WriteStatement(index), .{ .id = index }, options, program.now()),
        else => unreachable,
    }
}

fn end(program: *Program, index: usize, is_commit: bool) !void {
    if (!program.ledger.has_space()) return;
    const transaction = &program.ledger.transactions[index];
    const options = program.draw_options();
    var request = program.new_request(&options);
    request.transaction = index;
    request.is_end = true;
    request.wants_position = options.wants_position and is_commit;
    request.handle = if (is_commit) try program.pool.commit(transaction.id, &options, program.now()) else try program.pool.rollback(transaction.id, &options, program.now());
    transaction.state = if (is_commit) .committing else .rolled_back;
    program.ledger.drop_open(index);
    // The cancel of its last statement can still be on its way when its time was over before this.
    if (transaction.stops_at_ns > program.now()) transaction.stops_at_ns = never;
    program.ledger.add(&request);
}

fn abandon(program: *Program, index: usize) void {
    const transaction = &program.ledger.transactions[index];
    transaction.state = .rolled_back;
    program.ledger.drop_open(index);
    program.pool.abandon(transaction.id, program.now());
}
