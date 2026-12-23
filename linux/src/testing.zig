//! Only in test builds (build.sh test): takes commands as JSON on a unix
//! socket, so test/ can look inside the app. Keys and the mouse come from the
//! test's own X display.
const std = @import("std");
const gio = @import("gio");
const glib = @import("glib");
const gobject = @import("gobject");
const gtk = @import("gtk");
const global = @import("../../../global.zig");
const core = @import("spaceherd-core");
const json = core.json;
const app = @import("app.zig");
const code_views = @import("code_views.zig");
const webkit = @import("webkit.zig");
const util = @import("util.zig");

const gpa = std.heap.c_allocator;
var notes: std.ArrayList([]u8) = .empty;

pub fn note(comptime fmt: []const u8, args: anytype) void {
    notes.append(gpa, std.fmt.allocPrint(gpa, fmt, args) catch return) catch {};
}

pub fn start() void {
    const path = std.c.getenv("TEST_SOCKET") orelse return;
    const service = gio.SocketService.new();
    const address = gio.UnixSocketAddress.new(path);
    var err: ?*glib.Error = null;
    if (service.as(gio.SocketListener).addAddress(address.as(gio.SocketAddress), .stream, .default, null, null, &err) == 0) {
        std.log.err("test socket: {s}", .{err.?.f_message orelse ""});
        return;
    }
    util.signal(service, "incoming", &incoming, null);
    service.start();
}

fn incoming(_: *gio.SocketService, connection: *gio.SocketConnection, _: ?*gobject.Object, _: ?*anyopaque) callconv(.c) c_int {
    const stream = connection.as(gio.IOStream);
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = stream.getInputStream().read(&buf, buf.len, null, null);
        if (n <= 0) break;
        data.appendSlice(gpa, buf[0..@intCast(n)]) catch return 1;
    }
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const request = json.parse(arena.allocator(), data.items) catch return 1;
    if (std.mem.eql(u8, json.str(request, "op") orelse "", "js")) {
        if (!code_views.evaluate(json.str(request, "key"), json.str(request, "code") orelse "", &evaluated, util.ref(stream))) {
            reply(stream, "\"no view\"");
            util.unref(stream);
        }
        return 1;
    }
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var js: std.json.Stringify = .{ .writer = &out.writer };
    handle(arena.allocator(), request, &js) catch |err| {
        std.log.err("test request: {t}", .{err});
        reply(stream, "\"failed\"");
        return 1;
    };
    reply(stream, out.written());
    return 1;
}
fn reply(stream: *gio.IOStream, text: []const u8) void {
    _ = stream.getOutputStream().writeAll(@constCast(text.ptr), text.len, null, null, null);
    _ = stream.close(null, null);
}
fn evaluated(_: *code_views.Entry, value: ?*webkit.Value, data: ?*anyopaque) void {
    const stream: *gio.IOStream = @ptrCast(@alignCast(data));
    defer util.unref(stream);
    const v = value orelse return reply(stream, "\"ERR\"");
    const text = v.toJson(0) orelse return reply(stream, "null");
    defer glib.free(text);
    reply(stream, std.mem.span(text));
}

fn handle(a: std.mem.Allocator, r: json.Value, js: *std.json.Stringify) !void {
    const Op = enum { text, state, cell, link, drop, menu, idle, busy, clicked, log, quit };
    const surface = app.currentSurface() orelse return js.write("no terminal");
    const c = surface.core() orelse return js.write("no terminal");
    switch (std.meta.stringToEnum(Op, json.str(r, "op") orelse "") orelse return js.write("unknown op")) {
        .text => {
            var out: std.ArrayList(u8) = .empty;
            c.renderer_state.mutex.lockUncancelable(global.io());
            defer c.renderer_state.mutex.unlock(global.io());
            const t = c.renderer_state.terminal;
            const cells = try a.alloc(u32, t.cols);
            for (0..t.rows) |y| {
                _ = app.readRow(t, @intCast(y), cells.ptr);
                var end = cells.len;
                while (end > 0 and (cells[end - 1] == 0 or cells[end - 1] == ' ')) end -= 1;
                for (cells[0..end]) |cp| {
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(if (cp == 0) ' ' else @intCast(cp), &buf) catch continue;
                    try out.appendSlice(a, buf[0..n]);
                }
                try out.append(a, '\n');
            }
            try js.write(out.items);
        },
        .state => {
            const w = app.window().?;
            const grid = c.size.grid();
            try js.beginObject();
            try field(js, "title", if (w.getTitle()) |t| std.mem.span(t) else "");
            try field(js, "open", app.vscodeShown());
            try field(js, "ratio", app.ratio);
            try js.objectField("views");
            try code_views.writeKeys(js);
            try field(js, "message", code_views.shownMessage());
            try field(js, "active", code_views.activeUri());
            try field(js, "focus", if (app.terminalFocused()) "herdr" else if (code_views.hasFocus()) "vscode" else if (w.getFocus()) |f| std.mem.span(gobject.typeNameFromInstance(@ptrCast(@alignCast(f)))) else "none");
            try field(js, "exited", app.herdrExited());
            try field(js, "badge", app.badge);
            try field(js, "update", app.updateLabel(a));
            try field(js, "dark", app.is_dark);
            try field(js, "dragged", @as([]const u8, code_views.dragged orelse ""));
            try field(js, "size", try std.fmt.allocPrint(a, "{d}x{d}", .{ grid.columns, grid.rows }));
            try field(js, "width", w.as(gtk.Widget).getWidth());
            try field(js, "active_window", w.isActive() != 0);
            try field(js, "fullscreen", w.isFullscreen() != 0);
            try field(js, "divider", app.divider());
            try field(js, "page", code_views.origin());
            try js.endObject();
        },
        // The middle of a cell of the terminal, as a point of the display.
        .cell => {
            const scale = @import("../scale.zig").widgetSurfaceScale(surface.as(gtk.Widget));
            const at = struct {
                fn at(index: i64, cell: anytype, padding: anytype, s: f64) f32 {
                    return @floatCast(((@as(f64, @floatFromInt(index)) + 0.5) * @as(f64, @floatFromInt(cell)) + @as(f64, @floatFromInt(padding))) / s);
                }
            }.at;
            const x = at(json.int(r, "x") orelse 0, c.size.cell.width, c.size.padding.left, scale);
            const y = at(json.int(r, "y") orelse 0, c.size.cell.height, c.size.padding.top, scale);
            try js.write(app.onSurface(surface.as(gtk.Widget), x, y));
        },
        .link => {
            const l = app.linkAtCell(@intCast(json.int(r, "x") orelse 0), @intCast(json.int(r, "y") orelse 0));
            defer if (l) |x| gpa.free(x);
            try js.write(@as([]const u8, l orelse ""));
        },
        .drop => try js.write(app.drop(json.boolean(r, "vscode"), json.str(r, "text") orelse "", try json.strings(a, r, "files"))),
        .menu => {
            const name = try a.dupeSentinel(u8, json.str(r, "name") orelse "", 0);
            const group: *gio.ActionGroup = @ptrCast(@alignCast(app.window().?));
            const has = group.hasAction(name) != 0;
            if (has) group.activateAction(name, null);
            try js.write(has);
        },
        .idle => {
            code_views.closeIdle(std.math.maxInt(i64));
            try js.write("ok");
        },
        // From now on there's always a frame to draw, as on a slow computer.
        .busy => {
            _ = glib.idleAddFull(120, &alwaysBusy, null, null);
            try js.write("ok");
        },
        .clicked => {
            app.clickedNotification(json.str(r, "machine") orelse "", json.str(r, "workspace") orelse "");
            try js.write("ok");
        },
        .log => {
            try js.write(notes.items);
            for (notes.items) |n| gpa.free(n);
            notes.clearRetainingCapacity();
        },
        .quit => {
            app.quit();
            try js.write("ok");
        },
    }
}
fn alwaysBusy(_: ?*anyopaque) callconv(.c) c_int {
    return @intFromBool(app.window() != null);
}
fn field(js: *std.json.Stringify, name: []const u8, value: anytype) !void {
    try js.objectField(name);
    try js.write(value);
}
