"""stamp.py <tree> <anything>: a client that says how long it takes before each send of a query"""
import os, sys
os.chdir(sys.argv[1])
def sub(path, pairs):
    text = open(path).read()
    for old, new in pairs:
        assert text.count(old) == 1, (path, old)
        text = text.replace(old, new)
    open(path, "w").write(text)
clock = '''
pub inline fn cycles() u64 {
    if (builtin.cpu.arch == .aarch64) return asm volatile ("isb\\nmrs %[r], cntvct_el0"
        : [r] "=r" (-> u64),
    );
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdtsc"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
    );
    return @as(u64, hi) << 32 | lo;
}
'''
sub('io/send_now.zig', [("const system = std.posix.system;", "const system = std.posix.system;\nexport var stamp_before: u64 = 0;\nexport var stamp_after: u64 = 0;" + clock),
    ("    const answer = system.sendto", "    stamp_before = cycles();\n    defer stamp_after = cycles();\n    const answer = system.sendto")])
sub('bench/competitors/trompa/client.zig', [
    ('const assert = std.debug.assert;\n', 'const assert = std.debug.assert;\nconst builtin = @import("builtin");\nextern var stamp_before: u64;\nextern var stamp_after: u64;\nvar totals: [8]u64 = @splat(0);\nvar turns: u64 = 0;' + clock),
    ("""            while (try client.take()) |message| self.answer(&message);
            for (try client.tick()) |event| if (!client.inner.apply(event)) try self.apply(event);
""", """            while (try client.take()) |message| {
                const before = cycles();
                self.answer(&message);
                const after = cycles();
                totals[3] += before - woken;
                totals[4] += after - before;
                answered = after;
            }
            const driven = client.inner.drive();
            client.loop.wait_until(driven);
            const slept = cycles();
            if (stamp_before > woken) {
                totals[0] += stamp_before - woken;
                totals[1] += stamp_after - stamp_before;
                totals[2] += slept - stamp_after;
                turns += 1;
            }
            if (answered > woken) totals[5] += slept - answered;
            const events = client.events[0..try client.loop.tick(&client.events, rotor.constants.wait_ns_max)];
            woken = cycles();
            for (events) |event| if (!client.inner.apply(event)) try self.apply(event);
"""),
    ("        while (!self.has_ended) {", """        const from = cycles();
        const from_ns = client.now_ns();
        var woken: u64 = cycles();
        var answered: u64 = 0;
        defer {
            const each = @as(f64, @floatFromInt(client.now_ns() - from_ns)) / @as(f64, @floatFromInt(cycles() - from)) / @as(f64, @floatFromInt(turns));
            std.debug.print("STAMPS {d} turns:", .{turns});
            for (totals) |total| std.debug.print(" {d:.0}", .{@as(f64, @floatFromInt(total)) * each});
            std.debug.print(" ns (to send, send, to sleep, to answer, answer, to sleep)\\n", .{});
        }
        while (!self.has_ended) {"""),
])
