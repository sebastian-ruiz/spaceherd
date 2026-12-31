//! The C interface, for the macOS app (include/spaceherd.h). Strings that are
//! returned belong to the caller: free them with spaceherd_string_free.
const std = @import("std");
const core = @import("root.zig");
const text = core.text;
const json = core.json;
const Runtime = core.Runtime;

const gpa = std.heap.c_allocator;

fn span(s: ?[*:0]const u8) []const u8 {
    return if (s) |x| std.mem.span(x) else "";
}

fn give(s: []const u8) ?[*:0]u8 {
    return gpa.dupeSentinel(u8, s, 0) catch null;
}

fn check(result: anyerror!void) void {
    result catch |err| std.log.err("spaceherd core: {t}", .{err});
}

const Wakeup = *const fn (?*anyopaque) callconv(.c) void;

export fn spaceherd_new(wakeup: Wakeup, userdata: ?*anyopaque) ?*Runtime {
    const environ: std.process.Environ = .{ .block = .{ .slice = std.mem.span(std.c.environ) } };
    return Runtime.create(gpa, environ, wakeup, userdata) catch |err| {
        std.log.err("starting the spaceherd core: {t}", .{err});
        return null;
    };
}

export fn spaceherd_start(r: *Runtime) bool {
    r.start() catch |err| {
        std.log.err("starting the spaceherd core: {t}", .{err});
        return false;
    };
    return true;
}

export fn spaceherd_free(r: ?*Runtime) void {
    if (r) |x| x.destroy();
}

export fn spaceherd_string_free(s: ?[*:0]u8) void {
    if (s) |x| gpa.free(std.mem.span(x));
}

export fn spaceherd_next_event(r: *Runtime) ?[*:0]u8 {
    // Not r.unlock(): this must not wake the app that is already reading.
    r.lock();
    defer r.core.lock.unlock(r.io);
    const e = r.core.nextEvent() orelse return null;
    defer gpa.free(e);
    return give(e);
}

export fn spaceherd_config(r: *Runtime) ?[*:0]u8 {
    const s = json.write(gpa, r.core.config) catch return null;
    defer gpa.free(s);
    return give(s);
}

export fn spaceherd_env(r: *Runtime) ?[*:0]u8 {
    var w: std.Io.Writer.Allocating = .init(gpa);
    defer w.deinit();
    var js: std.json.Stringify = .{ .writer = &w.writer };
    writeEnv(&js, r) catch return null;
    return give(w.written());
}

fn writeEnv(js: *std.json.Stringify, r: *Runtime) !void {
    try js.beginObject();
    for (r.env.keys(), r.env.values()) |k, v| {
        try js.objectField(k);
        try js.write(v);
    }
    try js.endObject();
}

export fn spaceherd_state(r: *Runtime, key: [*:0]const u8) ?[*:0]u8 {
    r.lock();
    defer r.unlock();
    const s = json.write(gpa, json.get(r.core.state.data, span(key)) orelse return null) catch return null;
    defer gpa.free(s);
    return give(s);
}

export fn spaceherd_set_state(r: *Runtime, key: [*:0]const u8, value: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const v = json.parse(arena.allocator(), span(value)) catch return;
    check(r.core.state.setTop(span(key), v));
}

export fn spaceherd_title(r: *Runtime, title: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    check(r.core.onTitle(span(title)));
}

export fn spaceherd_osc(r: *Runtime, code: u32, payload: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    check(r.core.onOsc(code, span(payload)));
}

export fn spaceherd_bell(r: *Runtime) void {
    r.lock();
    defer r.unlock();
    check(r.core.onBell());
}

export fn spaceherd_focus(r: *Runtime, focused: bool) void {
    r.lock();
    defer r.unlock();
    r.core.focused = focused;
}

export fn spaceherd_toggle_vscode(r: *Runtime) void {
    r.lock();
    defer r.unlock();
    check(r.core.toggleVSCode());
}

export fn spaceherd_repin(r: *Runtime) void {
    r.lock();
    defer r.unlock();
    check(r.core.repinToFocusedPane());
}

export fn spaceherd_open_link(r: *Runtime, clicked: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    check(r.core.openLink(span(clicked)));
}

export fn spaceherd_message_link(r: *Runtime, link: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    check(r.core.onMessageLink(span(link)));
}

export fn spaceherd_view_closed(r: *Runtime, key: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    r.core.viewClosed(span(key));
}

export fn spaceherd_view_moved(r: *Runtime, key: [*:0]const u8, from: [*:0]const u8, to: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    check(r.core.viewMoved(span(key), span(from), span(to)));
}

export fn spaceherd_activate(r: *Runtime, machine: [*:0]const u8, workspace: [*:0]const u8) void {
    r.lock();
    defer r.unlock();
    check(r.core.activate(span(machine), span(workspace)));
}

export fn spaceherd_drop(r: *Runtime, resources: ?[*:0]const u8, fallback: ?[*:0]const u8, files: ?[*]const [*:0]const u8, count: usize) ?[*:0]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const list = a.alloc([]const u8, count) catch return null;
    if (count > 0) {
        for (list, (files orelse return null)[0..count]) |*to, from| to.* = span(from);
    }
    r.lock();
    defer r.unlock();
    const pastes = r.core.drop(a, span(resources), span(fallback), list) catch return null;
    return give(json.write(a, pastes) catch return null);
}

export fn spaceherd_code_command(r: *Runtime, install: bool) void {
    check(r.codeCommand(install));
}

export fn spaceherd_start_updates(r: *Runtime, version: [*:0]const u8, target: [*:0]const u8, url: ?[*:0]const u8, key: ?[*:0]const u8) void {
    var o: core.updates.Options = .{ .version = span(version), .target = span(target) };
    if (url) |x| {
        o.url = span(x);
        o.first_check_ms = 500;
    }
    if (key) |x| o.key = span(x);
    check(core.updates.Updates.start(r, o));
}

export fn spaceherd_check_updates(r: *Runtime) void {
    if (r.updates) |u| u.check();
}

export fn spaceherd_restart_to_update(r: *Runtime) void {
    if (r.updates) |u| u.restart();
}

export fn spaceherd_find_sequence(r: *Runtime) ?[*:0]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    return give((r.findSequence(a) catch null) orelse return null);
}

export fn spaceherd_forwards_to_vscode(code: [*:0]const u8, ctrl: bool, alt: bool, shift: bool, cmd: bool) bool {
    const platform: text.Platform = if (@import("builtin").os.tag == .macos) .mac else .linux;
    return text.forwardsToVSCode(span(code), .{ .ctrl = ctrl, .alt = alt, .shift = shift, .cmd = cmd }, platform);
}

export fn spaceherd_link_at(read: *const fn (?*anyopaque, u32, [*]u32) callconv(.c) bool, context: ?*anyopaque, cols: u32, rows: u32, x: u32, y: u32) ?[*:0]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const found = text.linkAt(arena.allocator(), .{ .context = context, .read = read }, cols, rows, x, y) catch return null;
    return give(found orelse return null);
}
