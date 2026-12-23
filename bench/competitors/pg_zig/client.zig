//! pg.zig's side of the comparison with other libraries. The header of ../trompa/client.zig says what each program
//! does. A call of pg.zig blocks its thread, so this program has a thread for each connection. pg.zig has no way to
//! send several statements in one round trip, so it has no batch.
const std = @import("std");
const pg = @import("pg");
const constants = @import("constants.zig");
const linux = std.os.linux;

const one = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1";
const many = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100";

const Mode = enum { closed, serve };
const Work = enum { one, many };

/// One request or one answer of the load generator.
const Message = extern struct { sequence: u32, key: u32 };

var completed: std.atomic.Value(u64) = .init(0);
var asked: std.atomic.Value(u32) = .init(0);

/// Runs one statement, and checks its rows.
fn run(connection: *pg.Conn, work: Work, key: u32) !void {
    const sql = if (work == .one) one else many;
    var result = try connection.queryOpts(sql, .{@as(i32, @intCast(key))}, .{ .cache_name = @tagName(work) });
    defer result.deinit();
    var rows: u32 = 0;
    var sum: u64 = 0;
    while (try result.next()) |row| {
        const id = try row.get(i32, 0);
        const email = try row.get([]const u8, 1);
        const name = try row.get([]const u8, 2);
        const is_active = try row.get(bool, 3);
        const created_at = try row.get(i64, 4);
        const seconds = @divExact(created_at, std.time.us_per_s) - constants.first_second;
        rows += 1;
        sum += @as(u64, @intCast(id)) + email.len + name.len + @intFromBool(is_active) + @as(u64, @intCast(seconds));
    }
    const expected: u32 = if (work == .one) 1 else constants.many_rows;
    if (rows != expected or sum != expected_sum(key, rows)) return error.WrongRows;
}

fn expected_sum(key: u32, rows: u32) u64 {
    var sum: u64 = 0;
    for (key..key + rows) |id| sum += 2 * id + constants.text_bytes + @intFromBool(id % 2 == 0);
    return sum;
}

fn keep_busy(connection: *pg.Conn, work: Work) void {
    while (true) {
        const key = (asked.fetchAdd(1, .monotonic) +% 1) *% constants.key_step % constants.keys + 1;
        run(connection, work, key) catch |err| std.debug.panic("{t}", .{err});
        _ = completed.fetchAdd(1, .monotonic);
    }
}

/// Each thread waits for the next request on the same socket. A read that blocks would give the requests to the
/// connections in turns. With an epoll of its own for each thread and EPOLLEXCLUSIVE, the kernel wakes the first thread
/// that is idle. So the next request goes to a server process that is still in the caches, as in the other programs.
fn answer(connection: *pg.Conn, work: Work, descriptor: i32) void {
    const poll: i32 = @intCast(linux.epoll_create1(0));
    var interest: linux.epoll_event = .{ .events = linux.EPOLL.IN | linux.EPOLL.EXCLUSIVE, .data = .{ .fd = descriptor } };
    std.debug.assert(linux.epoll_ctl(poll, linux.EPOLL.CTL_ADD, descriptor, &interest) == 0);
    while (true) {
        var ready: [1]linux.epoll_event = undefined;
        if (linux.epoll_wait(poll, &ready, ready.len, -1) != ready.len) continue;
        var message: Message = undefined;
        const bytes = std.mem.asBytes(&message);
        const count = linux.recvfrom(descriptor, bytes, bytes.len, linux.MSG.DONTWAIT, null, null);
        // Another thread was faster.
        if (linux.errno(count) == .AGAIN) continue;
        if (count != bytes.len) std.process.exit(0);
        run(connection, work, message.key) catch |err| std.debug.panic("{t}", .{err});
        if (linux.write(descriptor, bytes, bytes.len) != bytes.len) std.process.exit(0);
    }
}

const Mark = struct {
    completed: u64,
    wall_ns: i96,
    cpu_us: i64,

    fn of(io: std.Io) Mark {
        var usage: linux.rusage = undefined;
        std.debug.assert(linux.getrusage(linux.rusage.SELF, &usage) == 0);
        const seconds = usage.utime.sec + usage.stime.sec;
        return .{
            .completed = completed.load(.monotonic),
            .wall_ns = std.Io.Clock.awake.now(io).nanoseconds,
            .cpu_us = seconds * std.time.us_per_s + usage.utime.usec + usage.stime.usec,
        };
    }
};

/// Runs for a second first, and then it measures.
fn measure(io: std.Io, seconds: u32) !void {
    try io.sleep(.fromSeconds(1), .awake);
    const start: Mark = .of(io);
    try io.sleep(.fromSeconds(seconds), .awake);
    const end: Mark = .of(io);
    var buffer: [constants.line_bytes]u8 = undefined;
    const line = try std.fmt.bufPrint(&buffer, "{{\"statements\": {d}, \"wall_ns\": {d}, \"cpu_us\": {d}}}\n", .{
        end.completed - start.completed, end.wall_ns - start.wall_ns, end.cpu_us - start.cpu_us,
    });
    try std.Io.File.stdout().writeStreamingAll(io, line);
}

fn open_pool(init: std.process.Init, connections: u16) !*pg.Pool {
    const environment = init.environ_map;
    const is_secure = !std.mem.eql(u8, environment.get("PGSSLMODE").?, "disable");
    return pg.Pool.init(init.io, init.gpa, .{
        .size = connections,
        .connect = .{
            .host = environment.get("PGHOST").?,
            .port = try std.fmt.parseInt(u16, environment.get("PGPORT").?, 10),
            .tls = if (is_secure) .{ .verify_full = environment.get("PGSSLROOTCERT").? } else .off,
        },
        .auth = .{
            .username = environment.get("PGUSER").?,
            .password = environment.get("PGPASSWORD").?,
            .database = environment.get("PGDATABASE").?,
        },
    });
}

pub fn main(init: std.process.Init) !void {
    var arguments = init.minimal.args.iterate();
    _ = arguments.next();
    const mode = std.meta.stringToEnum(Mode, arguments.next().?).?;
    const work = std.meta.stringToEnum(Work, arguments.next().?).?;
    const connections = try std.fmt.parseInt(u16, arguments.next().?, 10);
    const last = try std.fmt.parseInt(u32, arguments.next().?, 10);

    const pool = try open_pool(init, connections);
    errdefer pool.deinit();
    for (0..connections) |_| {
        const connection = try pool.acquire();
        const thread = switch (mode) {
            .closed => try std.Thread.spawn(.{}, keep_busy, .{ connection, work }),
            .serve => try std.Thread.spawn(.{}, answer, .{ connection, work, @as(i32, @intCast(last)) }),
        };
        thread.detach();
    }
    if (mode == .closed) return measure(init.io, last);
    const ready: Message = .{ .sequence = 0, .key = 0 };
    _ = linux.write(@intCast(last), std.mem.asBytes(&ready), @sizeOf(Message));
    // The threads end the program when the load generator closes its end.
    while (true) try init.io.sleep(.fromSeconds(1), .awake);
}
