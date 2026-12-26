//! The load generator of the comparison (docs/performance.md): it asks one program for statements at a fixed rate,
//! and measures how long each one takes.
//!
//!     load <descriptor> <requests a second> <seconds>
//!
//! The descriptor is a Unix stream socket, and the program has its other end. A request is two numbers of 32 bits, a
//! sequence and a key, and the answer is the same two. Each request has a planned instant, and its time runs from
//! there, so a program that falls behind pays for the wait. The generator never sleeps, because a sleep would end
//! late. It prints one line of JSON.
const std = @import("std");
const linux = std.os.linux;
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const assert = std.debug.assert;

const Message = extern struct { sequence: u32, key: u32 };

const Load = struct {
    descriptor: i32,
    rate: u64,
    start_ns: u64,
    /// The requests of the whole run, and those of its first part, which is not counted.
    total: u32,
    warm: u32,
    sent: u32,
    answered: u32,
    /// The time of each answer and the delay of each send, both from the planned instant.
    times_ns: [limits.requests_max]u32,
    delays_ns: [limits.requests_max]u32,

    fn planned_ns(load: *const Load, sequence: u32) u64 {
        return load.start_ns + @as(u64, sequence) * std.time.ns_per_s / load.rate;
    }

    /// Sends each request whose instant has come, as many as the bound allows.
    fn send(load: *Load, now_ns: u64) !void {
        var batch: [limits.in_flight_max]Message = undefined;
        const free = limits.in_flight_max - (load.sent - load.answered);
        var count: usize = 0;
        for (batch[0..free]) |*message| {
            const sequence = load.sent + @as(u32, @intCast(count));
            if (sequence == load.total or load.planned_ns(sequence) > now_ns) break;
            message.* = .{ .sequence = sequence, .key = sequence *% constants.key_step % constants.keys + 1 };
            load.delays_ns[sequence] = clamp(now_ns - load.planned_ns(sequence));
            count += 1;
        }
        if (count == 0) return;
        const bytes = std.mem.sliceAsBytes(batch[0..count]);
        // The socket has space for all that is on its way.
        if (try checked(linux.write(load.descriptor, bytes.ptr, bytes.len)) != bytes.len) return error.ShortWrite;
        load.sent += @intCast(count);
    }

    fn receive(load: *Load) !void {
        var batch: [limits.in_flight_max]Message = undefined;
        const bytes = std.mem.sliceAsBytes(&batch);
        const count = checked(linux.read(load.descriptor, bytes.ptr, bytes.len)) catch |err| return switch (err) {
            error.WouldBlock => {},
            else => err,
        };
        if (count == 0) return error.ProgramEnded;
        assert(count % @sizeOf(Message) == 0);
        const now_ns = monotonic_ns();
        for (batch[0 .. count / @sizeOf(Message)]) |answer| {
            if (answer.sequence >= load.sent) return error.UnknownAnswer;
            load.times_ns[answer.sequence] = clamp(now_ns - load.planned_ns(answer.sequence));
            load.answered += 1;
        }
    }

    fn run(load: *Load) !void {
        const last_ns = load.planned_ns(load.total) + constants.patience_ns;
        while (load.answered < load.total) {
            const now_ns = monotonic_ns();
            // A program that is far behind ends the run, and the line says how many answers came.
            if (now_ns > last_ns) return;
            try load.send(now_ns);
            try load.receive();
        }
    }
};

fn clamp(ns: u64) u32 {
    return std.math.lossyCast(u32, ns);
}

fn checked(result: usize) !usize {
    return switch (linux.errno(result)) {
        .SUCCESS => result,
        .AGAIN => error.WouldBlock,
        else => error.SocketFailed,
    };
}

fn monotonic_ns() u64 {
    var time: linux.timespec = undefined;
    assert(linux.errno(linux.clock_gettime(.MONOTONIC, &time)) == .SUCCESS);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

var load_memory: Load = undefined;

pub fn main(init: std.process.Init) !void {
    var arguments = init.minimal.args.iterate();
    _ = arguments.next();
    const load = &load_memory;
    load.descriptor = @intCast(try number(&arguments));
    load.rate = try number(&arguments);
    const seconds = try number(&arguments);
    load.warm = @intCast(load.rate * constants.warm_ns / std.time.ns_per_s);
    const total = load.warm + load.rate * seconds;
    if (total > limits.requests_max) return error.TooManyRequests;
    load.total = @intCast(total);
    load.sent = 0;
    load.answered = 0;

    try wait_until_ready(load.descriptor);
    load.start_ns = monotonic_ns();
    try load.run();
    try report(load, init.io);
}

fn number(arguments: *std.process.Args.Iterator) !u64 {
    return std.fmt.parseInt(u64, arguments.next() orelse return error.MissingArgument, 10);
}

/// The program's first message says that its connections are open. Then no call on the socket waits.
fn wait_until_ready(descriptor: i32) !void {
    var message: Message = undefined;
    const bytes = std.mem.asBytes(&message);
    if (try checked(linux.read(descriptor, bytes, bytes.len)) != bytes.len) return error.ProgramEnded;
    const flags = try checked(linux.fcntl(descriptor, linux.F.GETFL, 0));
    const no_wait: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    _ = try checked(linux.fcntl(descriptor, linux.F.SETFL, flags | no_wait));
}

fn report(load: *Load, io: std.Io) !void {
    var buffer: [limits.line_bytes_max]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const counted = load.total - load.warm;
    try writer.print("{{\"planned\": {d}, \"answered\": {d}", .{ load.total, load.answered });
    if (load.answered == load.total) {
        const end_ns = monotonic_ns();
        const times = load.times_ns[load.warm..load.total];
        const delays = load.delays_ns[load.warm..load.total];
        try writer.print(", \"wall_ns\": {d}, \"bins\": [", .{end_ns - load.start_ns});
        try write_bins(&writer, times);
        std.mem.sort(u32, times, {}, std.sort.asc(u32));
        std.mem.sort(u32, delays, {}, std.sort.asc(u32));
        try writer.print("], \"p50_ns\": {d}, \"p99_ns\": {d}, \"p999_ns\": {d}, \"delay_p99_ns\": {d}", .{
            times[counted / 2], times[share_of(counted, 99, 100)], times[share_of(counted, 999, 1000)], delays[share_of(counted, 99, 100)],
        });
    }
    try writer.writeAll("}\n");
    try std.Io.File.stdout().writeStreamingAll(io, writer.buffered());
}

fn share_of(count: u32, part: u64, whole: u64) usize {
    return @intCast(count * part / whole);
}

/// The bin `n` counts the answers from 10^(n/20) µs to 10^((n+1)/20) µs.
fn write_bins(writer: *std.Io.Writer, times: []const u32) !void {
    var bins: [limits.bins_max]u32 = @splat(0);
    for (times) |time_ns| {
        const microseconds = @max(1, @as(f64, @floatFromInt(time_ns)) / constants.ns_per_us);
        const bin: usize = @intFromFloat(@log10(microseconds) * constants.bins_per_decade);
        bins[@min(bin, limits.bins_max - 1)] += 1;
    }
    for (bins, 0..) |count, index| try writer.print("{s}{d}", .{ if (index == 0) "" else ", ", count });
}
