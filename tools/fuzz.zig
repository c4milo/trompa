//! `zig build fuzz -- [<count> [<first seed>]]`: gives the decoder of `wire` broken messages, one stream and one broken
//! change of a table for each seed, and the arrays of `value` one broken array (docs/design.md §13). A seed gives the
//! same bytes on each machine, so a seed that fails is a test. `zig build test` runs the first seeds, and an hour of
//! seeds is the gate of step 2.
//!
//! A stream is a few of the messages that PostgreSQL sent (`fixtures.zig`), with some bytes changed. The
//! check reads it whole and in random parts. Both must give the same messages, no slice may leave the
//! stream, and no assertion or safety check may fail. An array that reads must write again and read back
//! as the same elements.
const std = @import("std");
const core = @import("core");
const value = @import("value");
const wire = @import("wire");

const count_default: u64 = 20_000;
const stream_bytes_max: usize = 2048;
const messages_max: usize = 6;
const changes_max: usize = 8;
/// The body that the check keeps whole. It is short enough that some streams have a longer one.
const kept_bytes: usize = 180;

const messages = each_of(wire.fixtures);
/// The changes of a table, as a server that replicates sends them.
const changes = each_of(wire.recorded_changes);

fn each_of(comptime recorded: type) [@typeInfo(recorded).@"struct".decls.len][]const u8 {
    const declarations = @typeInfo(recorded).@"struct".decls;
    var list: [declarations.len][]const u8 = undefined;
    for (declarations, &list) |declaration, *item| item.* = @field(recorded, declaration.name);
    return list;
}

/// Bytes that break a decoder more often than random ones: signs, ends and digits.
const edges = [_]u8{ 0x00, 0x01, 0x7f, 0x80, 0xff, ' ', '9' };

const Stream = struct {
    bytes: [stream_bytes_max]u8 = undefined,
    len: usize = 0,

    fn build(self: *Stream, random: std.Random) void {
        for (0..random.intRangeAtMost(usize, 1, messages_max)) |_| {
            self.append(messages[random.uintLessThan(usize, messages.len)]);
        }
        for (0..random.uintAtMost(usize, changes_max)) |_| self.change(random);
    }

    fn append(self: *Stream, bytes: []const u8) void {
        const count = @min(bytes.len, self.bytes.len - self.len);
        @memcpy(self.bytes[self.len..][0..count], bytes[0..count]);
        self.len += count;
    }

    fn change(self: *Stream, random: std.Random) void {
        if (self.len == 0) return;
        const at = random.uintLessThan(usize, self.len);
        switch (random.uintLessThan(u8, 5)) {
            0 => self.bytes[at] = random.int(u8),
            1 => self.bytes[at] = edges[random.uintLessThan(usize, edges.len)],
            2 => self.bytes[at] ^= @as(u8, 1) << random.int(u3),
            3 => self.len = at,
            else => self.remove(at, random.uintLessThan(usize, 6)),
        }
    }

    fn remove(self: *Stream, at: usize, wanted: usize) void {
        const count = @min(wanted, self.len - at);
        std.mem.copyForwards(u8, self.bytes[at..], self.bytes[at + count .. self.len]);
        self.len -= count;
    }
};

/// What one read of a stream gave: a hash of each message in order, and how the stream ended.
const Outcome = struct {
    hash: u64 = 0,
    message_count: usize = 0,
    end: enum { incomplete, malformed, too_long } = .incomplete,
};

/// Reads the stream as a connection does. Each pass sees more of it, by a random count of bytes.
fn read_stream(stream: []const u8, random: ?std.Random) Outcome {
    var outcome: Outcome = .{};
    var taken: usize = 0;
    var arrived: usize = if (random == null) stream.len else 0;
    // Each pass takes a message or lets a byte arrive, so the length of the stream bounds the loop.
    for (0..2 * stream.len + 1) |_| {
        check_whole_row(stream[taken..arrived]);
        const step = wire.frame.next(stream[taken..arrived], kept_bytes) catch {
            outcome.end = .malformed;
            return outcome;
        };
        switch (step) {
            .incomplete => {
                if (arrived == stream.len) return outcome;
                arrived += random.?.intRangeAtMost(usize, 1, stream.len - arrived);
            },
            .too_long => |long| {
                std.debug.assert(long.body_bytes > kept_bytes);
                outcome.end = .too_long;
                return outcome;
            },
            .frame => |frame| {
                taken += frame.bytes();
                const message = wire.Message.parse(&frame) catch {
                    outcome.end = .malformed;
                    return outcome;
                };
                outcome.hash = hash_message(outcome.hash, stream, &message);
                outcome.message_count += 1;
            },
        }
    }
    unreachable;
}

/// The short way to find a row must say the same as the long one.
fn check_whole_row(input: []const u8) void {
    const body = find_row(input);
    const len = wire.row.whole_len(input, kept_bytes);
    std.debug.assert(std.meta.eql(len, if (body) |found| wire.constants.header_bytes + found.len else null));
    if (body == null) return;
    const row = wire.row.take(input).row;
    const parsed: ?wire.row.Row = wire.row.Row.parse(body.?) catch null;
    std.debug.assert(std.meta.eql(parsed, if (row.holds_its_values()) row else null));
}

fn find_row(input: []const u8) ?[]const u8 {
    const step = wire.frame.next(input, kept_bytes) catch return null;
    if (step != .frame or step.frame.tag != .data_row) return null;
    return if (step.frame.body.len < @sizeOf(u16)) null else step.frame.body;
}

/// Reads each part of a message, and adds it to the hash.
fn hash_message(seed: u64, stream: []const u8, message: *const wire.Message) u64 {
    var hasher = std.hash.Wyhash.init(seed);
    hasher.update(@tagName(message.*));
    switch (message.*) {
        .data_row => |row| {
            var columns = row.columns();
            while (columns.left > 0) add(&hasher, stream, columns.take() orelse continue);
            std.debug.assert(columns.reader.rest().len == 0);
        },
        .row_description => |description| {
            var columns = description.columns();
            while (columns.left > 0) add(&hasher, stream, columns.take().name);
            std.debug.assert(columns.reader.rest().len == 0);
        },
        .parameter_description => |description| {
            for (0..description.count()) |index| std.hash.autoHash(&hasher, description.type_id(@intCast(index)));
        },
        .error_response, .notice_response => |report| {
            add(&hasher, stream, report.message);
            for ([_]?[]const u8{ report.detail, report.hint, report.schema, report.table, report.column, report.data_type, report.constraint }) |field| {
                add(&hasher, stream, field orelse continue);
            }
        },
        .command_complete => |tag| {
            add(&hasher, stream, tag.text);
            std.hash.autoHash(&hasher, tag.rows);
        },
        .notification_response => |notification| add(&hasher, stream, notification.payload),
        .parameter_status => |setting| add(&hasher, stream, setting.value),
        .backend_key_data => |key| add(&hasher, stream, key.secret),
        else => {},
    }
    return hasher.final();
}

fn add(hasher: *std.hash.Wyhash, stream: []const u8, part: []const u8) void {
    const start = @intFromPtr(part.ptr) - @intFromPtr(stream.ptr);
    std.debug.assert(start <= stream.len and part.len <= stream.len - start);
    hasher.update(part);
}

/// Runs one seed. It panics on a fault, so the caller prints the seed first.
fn run_seed(seed: u64) Outcome {
    var generator = std.Random.DefaultPrng.init(seed);
    const random = generator.random();
    var stream: Stream = .{};
    stream.build(random);
    const bytes = stream.bytes[0..stream.len];
    const whole = read_stream(bytes, null);
    const parts = read_stream(bytes, random);
    if (!std.meta.eql(whole, parts)) std.debug.panic("seed {d}: whole {any}, in parts {any}", .{ seed, whole, parts });
    return whole;
}

/// One change of a table, with some bytes changed. Returns whether it still read.
fn run_change_seed(seed: u64) bool {
    var generator = std.Random.DefaultPrng.init(seed);
    const random = generator.random();
    var stream: Stream = .{};
    stream.append(changes[random.uintLessThan(usize, changes.len)]);
    for (0..random.uintAtMost(usize, changes_max)) |_| stream.change(random);
    const bytes = stream.bytes[0..stream.len];
    const found = wire.replication.FromServer.parse(bytes) catch return false;
    if (found == .keepalive) return true;
    const change = wire.change.Change.parse(found.log_data.data) catch return false;
    check_change(bytes, &change);
    return true;
}

/// Reads each part of a change. All of them lie in its bytes.
fn check_change(bytes: []const u8, change: *const wire.change.Change) void {
    var hasher = std.hash.Wyhash.init(0);
    switch (change.*) {
        .begin, .commit, .origin, .type_name => {},
        .table => |table| {
            var columns = table.columns();
            while (columns.left > 0) add(&hasher, bytes, columns.take().name);
            std.debug.assert(columns.reader.rest().len == 0);
        },
        .insert => |insert| check_tuple(bytes, &insert.new),
        .update => |update| {
            if (update.old) |old| check_tuple(bytes, &old.tuple);
            check_tuple(bytes, &update.new);
        },
        .delete => |delete| check_tuple(bytes, &delete.old.tuple),
        .truncate => |truncate| for (0..truncate.table_count) |index| std.hash.autoHash(&hasher, truncate.table(index)),
    }
}

fn check_tuple(bytes: []const u8, tuple: *const wire.change.Tuple) void {
    var hasher = std.hash.Wyhash.init(0);
    var columns = tuple.columns();
    while (columns.left > 0) switch (columns.take()) {
        .null, .unchanged => {},
        .text, .binary => |part| add(&hasher, bytes, part),
    };
    std.debug.assert(columns.reader.rest().len == 0);
}

/// One array of random elements, with some bytes changed.
fn run_array_seed(seed: u64) bool {
    var generator = std.Random.DefaultPrng.init(seed);
    const random = generator.random();
    return switch (random.uintLessThan(u8, 7)) {
        0 => check_array(?i32, random),
        1 => check_array(?[]const u8, random),
        2 => check_array(value.Timestamp, random),
        3 => check_array(?value.Numeric, random),
        4 => check_array(Label, random),
        5 => check_array(value.Hstore, random),
        else => check_array(?value.Jsonb, random),
    };
}

const Label = enum { sad, ok, @"very happy" };

const array_elements_max: usize = 6;
/// Where an array has the type of its elements: behind its length, the count of its dimensions and its flags.
const element_type_start: usize = 4 + 4 + 4;

/// Returns whether the broken array still read.
fn check_array(comptime Element: type, random: std.Random) bool {
    const statement = ArrayStatement(Element);
    var elements: [array_elements_max]Element = undefined;
    const count = random.uintAtMost(usize, elements.len);
    for (elements[0..count]) |*element| element.* = random_element(Element, random);
    var stream: Stream = .{};
    var writer = core.Writer.init(&stream.bytes);
    write_array(Element, &writer, elements[0..count]);
    stream.len = writer.index;
    for (0..random.uintAtMost(usize, changes_max)) |_| stream.change(random);

    const row = statement.read_row(stream.bytes[0..stream.len]) catch return false;
    var found: [stream_bytes_max / @sizeOf(i32)]Element = undefined;
    var found_count: usize = 0;
    var iterator = row.array.iterator();
    while (iterator.next()) |element| : (found_count += 1) found[found_count] = element;
    std.debug.assert(found_count == row.array.count);

    var again_bytes: [stream_bytes_max]u8 = undefined;
    var again = core.Writer.init(&again_bytes);
    // A moment that PostgreSQL's count can hold and that has passed the read can always be written.
    write_array(Element, &again, found[0..found_count]);
    const back = statement.read_row(again.written()) catch unreachable;
    std.debug.assert(back.array.count == row.array.count);
    // A `numeric` can come with zeros at its ends, and no write sends them. Each other type has one form.
    if (Element == ?value.Numeric) {
        var numbers = back.array.iterator();
        for (found[0..found_count]) |number| std.debug.assert(std.meta.eql(number, numbers.next().?));
    } else {
        std.debug.assert(std.mem.eql(u8, back.array.elements, row.array.elements));
    }
    return true;
}

fn ArrayStatement(comptime Element: type) type {
    return value.Statement("SELECT $1", struct { array: []const Element }, struct { array: value.Array(Element) });
}

/// Writes an array as a server does. A parameter fits each type of text, so it does not say which one its elements have.
/// A server says it.
fn write_array(comptime Element: type, writer: *core.Writer, elements: []const Element) void {
    ArrayStatement(Element).write_parameters(writer, &.{ .array = elements }) catch unreachable;
    if (Element == ?[]const u8) writer.overwrite_int(u32, element_type_start, @intFromEnum(value.TypeId.text));
}

fn random_element(comptime Element: type, random: std.Random) Element {
    if (@typeInfo(Element) == .optional) {
        return if (random.boolean()) random_element(@typeInfo(Element).optional.child, random) else null;
    }
    return switch (Element) {
        i32 => random.int(i32),
        []const u8 => texts[random.uintLessThan(usize, texts.len)],
        value.Timestamp => .{ .unix_microseconds = random.int(i48) },
        value.Numeric => .{ .coefficient = random.int(i128) >> random.int(u7), .scale = random.int(u6) },
        Label => random.enumValue(Label),
        value.Hstore => .from(pairs[0..random.uintAtMost(usize, pairs.len)]),
        value.Jsonb => .{ .text = texts[random.uintLessThan(usize, texts.len)] },
        else => comptime unreachable,
    };
}

const texts = [_][]const u8{ "", "a", "caf\u{e9}", "\u{1f418}", "a text of more than thirty-two bytes \u{e9}\u{e9}" };
const pairs = [_]value.Hstore.Pair{ .{ .key = "a", .value = "1" }, .{ .key = "bb", .value = null } };

/// The seed that runs now, which the panic handler prints.
threadlocal var current_seed: u64 = 0;

pub const panic = std.debug.FullPanic(struct {
    fn panic(message: []const u8, address: ?usize) noreturn {
        std.debug.print("fuzz: seed {d} fails: zig build fuzz -- 1 {d}\n", .{ current_seed, current_seed });
        std.debug.defaultPanic(message, address);
    }
}.panic);

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    const count = if (arguments.len > 1) try std.fmt.parseInt(u64, arguments[1], 10) else count_default;
    const first = if (arguments.len > 2) try std.fmt.parseInt(u64, arguments[2], 10) else 0;
    var ends = std.EnumArray(@FieldType(Outcome, "end"), u64).initFill(0);
    var message_count: u64 = 0;
    var array_count: u64 = 0;
    var change_count: u64 = 0;
    for (first..first + count) |seed| {
        current_seed = seed;
        const outcome = run_seed(seed);
        ends.getPtr(outcome.end).* += 1;
        message_count += outcome.message_count;
        array_count += @intFromBool(run_array_seed(seed));
        change_count += @intFromBool(run_change_seed(seed));
    }
    std.debug.print("fuzz: {d} seeds from {d}: {d} messages read; {d} streams ended whole, {d} malformed, {d} too long; {d} arrays and {d} changes read\n", .{
        count, first, message_count, ends.get(.incomplete), ends.get(.malformed), ends.get(.too_long), array_count, change_count,
    });
}

// Tests.

test "the first seeds find no fault, and reach each end of a stream" {
    var ends = std.EnumSet(@FieldType(Outcome, "end")).initEmpty();
    var message_count: usize = 0;
    for (0..count_default) |seed| {
        current_seed = seed;
        const outcome = run_seed(seed);
        ends.insert(outcome.end);
        message_count += outcome.message_count;
    }
    try std.testing.expectEqual(std.EnumSet(@FieldType(Outcome, "end")).initFull(), ends);
    try std.testing.expect(message_count > count_default);
}

test "the first seeds find no fault in an array, and some of them still read" {
    var array_count: usize = 0;
    for (0..count_default) |seed| {
        current_seed = seed;
        array_count += @intFromBool(run_array_seed(seed));
    }
    try std.testing.expect(array_count > count_default / 10 and array_count < count_default);
}

test "the first seeds find no fault in a change, and some of them still read" {
    var change_count: usize = 0;
    for (0..count_default) |seed| {
        current_seed = seed;
        change_count += @intFromBool(run_change_seed(seed));
    }
    try std.testing.expect(change_count > count_default / 10 and change_count < count_default);
}
