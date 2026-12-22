//! Runs the text logic on JSON lines from stdin, for comparing it with the
//! JavaScript (test/compare.js). Each line is [function, args…].
const std = @import("std");
const core = @import("core");
const text = core.text;
const json = core.json;
const Value = json.Value;

fn s(v: Value) []const u8 {
    return if (v == .string) v.string else "";
}
fn opt(v: Value) ?[]const u8 {
    return if (v == .string) v.string else null;
}

fn call(a: std.mem.Allocator, name: []const u8, x: []const Value, w: *std.Io.Writer) !void {
    const eq = std.mem.eql;
    if (eq(u8, name, "parseTitle")) {
        try out(w, text.parseTitle(s(x[0])));
    } else if (eq(u8, name, "matchesHost")) {
        var names: std.ArrayList([]const u8) = .empty;
        for (x[0].array.items) |n| try names.append(a, s(n));
        try out(w, text.matchesHost(names.items, s(x[1])));
    } else if (eq(u8, name, "sshHost")) {
        try out(w, text.sshHost(s(x[0])));
    } else if (eq(u8, name, "machineId")) {
        try out(w, try text.machineId(a, s(x[0])));
    } else if (eq(u8, name, "vscodeUrl")) {
        try out(w, try text.vscodeUrl(a, x[0].integer, s(x[1]), s(x[2])));
    } else if (eq(u8, name, "parseLink")) {
        try out(w, try text.parseLink(a, s(x[0]), opt(x[1]), opt(x[2])));
    } else if (eq(u8, name, "dropText")) {
        var files: std.ArrayList([]const u8) = .empty;
        for (x[2].array.items) |n| try files.append(a, s(n));
        try out(w, try text.dropText(a, s(x[0]), s(x[1]), files.items, opt(x[3]), opt(x[4])));
    } else if (eq(u8, name, "linkAt")) {
        const Screen = struct {
            lines: []const Value,
            fn read(context: ?*anyopaque, y: u32, cells: [*]u32) callconv(.c) bool {
                const self: *@This() = @ptrCast(@alignCast(context));
                if (y >= self.lines.len) return false;
                for (self.lines[y].array.items, 0..) |c, i| cells[i] = @intCast(c.integer);
                return true;
            }
        };
        var screen: Screen = .{ .lines = x[0].array.items };
        const cols: u32 = @intCast(screen.lines[0].array.items.len);
        try out(w, try text.linkAt(a, .{ .context = &screen, .read = Screen.read }, cols, @intCast(screen.lines.len), @intCast(x[1].integer), @intCast(x[2].integer)));
    } else if (eq(u8, name, "findSequence")) {
        try out(w, try text.findSequence(a, s(x[0])));
    } else if (eq(u8, name, "forwards")) {
        const b = struct {
            fn b(v: Value) bool {
                return v == .bool and v.bool;
            }
        }.b;
        try out(w, text.forwardsToVSCode(s(x[0]), .{ .ctrl = b(x[1]), .alt = b(x[2]), .shift = b(x[3]), .cmd = b(x[4]) }, if (eq(u8, s(x[5]), "darwin")) .mac else .linux));
    } else if (eq(u8, name, "osc")) {
        try out(w, text.parseOsc(@intCast(x[0].integer), s(x[1])));
    } else if (eq(u8, name, "codeInstallHint")) {
        try out(w, try text.codeInstallHint(a, s(x[0]), s(x[1]), x[2].bool, s(x[3])));
    } else if (eq(u8, name, "openRequest")) {
        const r = try text.openRequest(a, x[0]);
        try out(w, if (r) |q| @as(?struct { kind: []const u8, path: []const u8 }, .{ .kind = &.{q.kind}, .path = q.path }) else null);
    } else if (eq(u8, name, "workspaceFolder")) {
        try out(w, text.workspaceFolder(x[0], s(x[1])));
    } else if (eq(u8, name, "config")) {
        try out(w, try core.config.merge(a, opt(x[0]), s(x[1]), if (eq(u8, s(x[2]), "darwin")) .mac else .linux));
    } else if (eq(u8, name, "pretty")) {
        try out(w, try json.writePretty(a, x[0]));
    } else if (eq(u8, name, "remote")) {
        try out(w, try core.scripts.remote(a, x[0].integer, s(x[1])));
    } else if (eq(u8, name, "scripts")) {
        try out(w, [_][]const u8{ core.scripts.code_command, core.scripts.download_cli });
    } else if (eq(u8, name, "session")) {
        try session(a, x, w);
    } else return error.UnknownFunction;
}

/// Drives a Core by hand, with a clock the test sets: machines, then steps of
/// [what, args…]. Gives the events after each step, and state.json at the end.
fn session(a: std.mem.Allocator, x: []const Value, w: *std.Io.Writer) !void {
    var c: core.Core = .{
        .gpa = test_gpa,
        .io = test_io,
        .config = x[0],
        .state = try .load(test_gpa, test_io, s(x[1])),
        .test_clock = 1000,
    };
    defer c.deinit();
    for (json.items(x[0], "machines")) |def| {
        const m = try c.addMachine(def);
        try m.setToken("tok");
    }
    try w.writeByte('[');
    for (x[2].array.items) |step| {
        const v = step.array.items;
        const what = s(v[0]);
        const eq = std.mem.eql;
        const m = if (v.len > 1 and v[1] == .integer and !eq(u8, what, "wait")) c.machines.items[@intCast(v[1].integer)] else undefined;
        if (eq(u8, what, "wait")) {
            // The timer fires at its deadline, not after the whole wait.
            const end = c.test_clock.? + v[1].integer;
            while (c.deadline()) |d| {
                if (d > end) break;
                c.test_clock = @max(d, c.test_clock.?);
                try c.tick();
            }
            c.test_clock = end;
        } else if (eq(u8, what, "title")) {
            try c.onTitle(s(v[1]));
        } else if (eq(u8, what, "snapshot")) {
            const encoded = try json.write(a, v[2]);
            try c.onSnapshot(m, try std.json.parseFromSlice(Value, test_gpa, encoded, .{ .allocate = .alloc_always }));
        } else if (eq(u8, what, "focused")) {
            try c.onWorkspaceFocused(m, s(v[2]));
        } else if (eq(u8, what, "hostname")) {
            try c.learnHostname(m, s(v[2]));
        } else if (eq(u8, what, "status")) {
            try m.setStatus("{s}", .{s(v[2])});
        } else if (eq(u8, what, "ready")) {
            try m.vscodeReady();
        } else if (eq(u8, what, "toggle")) {
            try c.toggleVSCode();
        } else if (eq(u8, what, "repin")) {
            try c.repinToFocusedPane();
        } else if (eq(u8, what, "app_focus")) {
            c.focused = v[1].bool;
        } else return error.UnknownStep;
        while (c.nextEvent()) |e| {
            defer test_gpa.free(e);
            try w.print("{s},", .{e});
        }
        try w.writeAll("\"-\",");
    }
    try w.writeAll(try json.write(a, c.state.data));
    try w.writeByte(']');
}

var test_gpa: std.mem.Allocator = undefined;
var test_io: std.Io = undefined;

fn out(w: *std.Io.Writer, v: anytype) !void {
    try std.json.Stringify.value(v, .{ .emit_null_optional_fields = true }, w);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa; // reports leaks in debug builds
    test_gpa = gpa;
    test_io = init.io;
    var in_buf: [1 << 20]u8 = undefined;
    var in: std.Io.File.Reader = .init(.stdin(), init.io, &in_buf);
    var out_buf: [65536]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &out_buf);
    while (try in.interface.takeDelimiter('\n')) |line| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const v = try json.parse(arena.allocator(), line);
        try call(arena.allocator(), v.array.items[0].string, v.array.items[1..], &stdout.interface);
        try stdout.interface.writeByte('\n');
    }
    try stdout.interface.flush();
}
