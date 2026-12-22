//! config.json and state.json under ~/.config/spaceherd, the same files the
//! Electron app uses.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const Value = json.Value;
const Platform = @import("text.zig").Platform;

/// The defaults are explained in src/main/config.js.
const defaults =
    \\{
    \\  "herdr": { "command": "herdr", "args": [] },
    \\  "machines": [],
    \\  "folderOverrides": {},
    \\  "updates": "notify",
    \\  "maxLiveViews": 4,
    \\  "idleViewMinutes": 30,
    \\  "vscodeUserSettings": {
    \\    "window.menuBarVisibility": "classic",
    \\    "chat.disableAIFeatures": true,
    \\    "terminal.integrated.hideOnStartup": "always",
    \\    "workbench.secondarySideBar.defaultVisibility": "hidden"
    \\  },
    \\  "terminalWidth": 0.42,
    \\  "notifications": { "system": "never", "events": ["blocked", "done", "herdr"], "bounce": false },
    \\  "terminal": { "fontFamily": "", "fontSize": 13, "fontWeight": 400, "fontWeightBold": 700, "macOptionIsMeta": false }
    \\}
;

/// The user's config over the defaults. `user` is config.json's text, or null.
pub fn merge(arena: Allocator, user: ?[]const u8, hostname: []const u8, platform: Platform) !Value {
    var out = try json.parse(arena, defaults);
    var local: Value = try json.parse(arena, "{\"id\":\"local\",\"type\":\"local\",\"hostnames\":[],\"vscodePort\":47800}");
    try local.object.getPtr("hostnames").?.array.append(.{ .string = hostname });
    try out.object.getPtr("machines").?.array.append(local);
    if (platform == .linux) {
        const t = &out.object.getPtr("terminal").?.object;
        try t.put(arena, "fontSize", .{ .integer = 12 });
        try t.put(arena, "fontWeight", .{ .integer = 300 });
        try t.put(arena, "fontWeightBold", .{ .integer = 600 });
    }
    const u = json.parse(arena, user orelse "{}") catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return out,
    };
    if (u != .object) return out;
    var it = u.object.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        const nested = for ([_][]const u8{ "herdr", "notifications", "terminal", "vscodeUserSettings" }) |n| {
            if (std.mem.eql(u8, n, key)) break true;
        } else false;
        if (!nested) {
            try out.object.put(arena, key, e.value_ptr.*);
        } else if (e.value_ptr.* == .object) {
            const into = &out.object.getPtr(key).?.object;
            var inner = e.value_ptr.object.iterator();
            while (inner.next()) |x| try into.put(arena, x.key_ptr.*, x.value_ptr.*);
        }
    }
    return out;
}

/// state.json: pinned folders, spaces with VS Code open, learned hostnames…
pub const State = struct {
    arena: std.heap.ArenaAllocator,
    io: Io,
    path: []const u8,
    data: Value,

    pub fn load(gpa: Allocator, io: Io, path: []const u8) !State {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const p = try a.dupe(u8, path);
        var s: State = .{ .arena = undefined, .io = io, .path = p, .data = undefined };
        s.data = try s.read(a);
        s.arena = arena;
        return s;
    }

    pub fn deinit(s: *State) void {
        s.arena.deinit();
    }

    fn read(s: *State, a: Allocator) !Value {
        if (Io.Dir.cwd().readFileAlloc(s.io, s.path, a, .limited(16 << 20))) |text| {
            if (json.parse(a, text)) |v| {
                if (v == .object) return v;
            } else |err| if (err == error.OutOfMemory) return error.OutOfMemory;
        } else |err| if (err == error.OutOfMemory) return error.OutOfMemory;
        return json.parse(a, "{\"pinnedFolders\":{}}");
    }

    pub fn get(s: *const State, section: []const u8, key: []const u8) ?Value {
        return json.get(json.get(s.data, section), key);
    }

    /// Sets section[key], or removes it when `value` is null, and saves. The
    /// file is read again first: the Electron app may have changed it.
    pub fn set(s: *State, section: []const u8, key: []const u8, value: ?Value) !void {
        const a = s.arena.allocator();
        if (Io.Dir.cwd().access(s.io, s.path, .{})) |_| {
            s.data = try s.read(a);
        } else |_| {}
        const obj = &s.data.object;
        const entry = try obj.getOrPut(a, try a.dupe(u8, section));
        if (!entry.found_existing or entry.value_ptr.* != .object) entry.value_ptr.* = .{ .object = .empty };
        const into = &entry.value_ptr.object;
        if (value) |v| {
            try into.put(a, try a.dupe(u8, key), try copy(a, v));
        } else _ = into.orderedRemove(key);
        try s.save();
    }

    /// Sets a top-level value.
    pub fn setTop(s: *State, key: []const u8, value: Value) !void {
        const a = s.arena.allocator();
        if (Io.Dir.cwd().access(s.io, s.path, .{})) |_| {
            s.data = try s.read(a);
        } else |_| {}
        try s.data.object.put(a, try a.dupe(u8, key), try copy(a, value));
        try s.save();
    }

    fn save(s: *State) !void {
        const gpa = s.arena.child_allocator;
        const text = try json.writePretty(gpa, s.data);
        defer gpa.free(text);
        const line = try std.mem.concat(gpa, u8, &.{ text, "\n" });
        defer gpa.free(line);
        try writeAtomic(gpa, s.io, s.path, line, 0o644);
    }
};

fn copy(a: Allocator, v: Value) !Value {
    const text = try json.write(a, v);
    return json.parse(a, text);
}

/// Replaces a file in one step, following a symlink to the real file.
pub fn writeAtomic(gpa: Allocator, io: Io, path: []const u8, data: []const u8, mode: std.posix.mode_t) !void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const real = if (Io.Dir.cwd().realPathFile(io, path, &buf)) |n| buf[0..n] else |_| path;
    const tmp = try std.mem.concat(gpa, u8, &.{ real, ".spaceherd-tmp" });
    defer gpa.free(tmp);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = data, .flags = .{ .permissions = .fromMode(mode) } });
    try Io.Dir.rename(.cwd(), tmp, .cwd(), real, io);
}
