//! VS Code: one web view per space, kept alive while hidden so switching back
//! is instant. The least recently used ones are closed beyond maxLiveViews,
//! and ones not shown for idleViewMinutes.
//!
//! A view's extension host runs on the machine's VS Code server, which keeps
//! it for a while after an abrupt disconnect. Leaving the page, as closing a
//! browser tab does, lets VS Code end it right away.
const std = @import("std");
const gio = @import("gio");
const glib = @import("glib");
const gobject = @import("gobject");
const gtk = @import("gtk");
const core = @import("spaceherd-core");
const json = core.json;
const webkit = @import("webkit.zig");
const app = @import("app.zig");
const util = @import("util.zig");
const signal = util.signal;

const log = std.log.scoped(.spaceherd);
const gpa = std.heap.c_allocator;

const settings_js = @embedFile("web/user-settings.js");
const quick_open_js = @embedFile("web/quick-open.js");
const close_js = @embedFile("web/close.js");
const empty_page = "about:blank";

pub const Entry = struct {
    key: [:0]u8,
    machine: [:0]u8,
    /// Loaded again when the page fails or ends.
    url: [:0]u8,
    view: *webkit.WebView,
    last_used: i64,
    /// Held by the lists here, and by calls into the page that are under way.
    refs: u32 = 1,
    closing: bool = false,
    force: bool = false,
    /// On an empty page of VS Code's origin, to write the user settings.
    preparing: bool = false,
    gone: bool = false,

    fn widget(e: *Entry) *gtk.Widget {
        return @ptrCast(@alignCast(e.view));
    }
    fn ref(e: *Entry) *Entry {
        e.refs += 1;
        return e;
    }
    fn unref(e: *Entry) void {
        e.refs -= 1;
        if (e.refs > 0) return;
        util.unref(e.view);
        gpa.free(e.key);
        gpa.free(e.machine);
        gpa.free(e.url);
        gpa.destroy(e);
    }
};

var stack: *gtk.Stack = undefined;
var blank: *gtk.Widget = undefined;
var message_page: *gtk.Widget = undefined;
var message_text: *gtk.Label = undefined;
var message_detail: *gtk.Label = undefined;
var message_button: *gtk.Button = undefined;
var message_link: ?[:0]u8 = null;

var entries: std.ArrayList(*Entry) = .empty;
/// Forced out: their keys are free for new views.
var leaving: std.ArrayList(*Entry) = .empty;
var active: ?*Entry = null;
var sessions: std.StringHashMapUnmanaged(*webkit.Session) = .empty;
var all_closed: ?*const fn () void = null;
/// The files VS Code put in the last drag (web/drag.js).
pub var dragged: ?[:0]u8 = null;

pub fn init() *gtk.Widget {
    stack = gtk.Stack.new();
    const w = stack.as(gtk.Widget);
    w.addCssClass("spaceherd-vscode");
    w.setHexpand(1);
    w.setVexpand(1);
    blank = gtk.Box.new(.vertical, 0).as(gtk.Widget);
    _ = stack.addChild(blank);

    const box = gtk.Box.new(.vertical, 12);
    message_page = box.as(gtk.Widget);
    message_page.setValign(.center);
    message_page.setHalign(.center);
    message_page.setMarginStart(16);
    message_page.setMarginEnd(16);
    message_text = label("spaceherd-message");
    message_detail = label("spaceherd-detail");
    message_detail.setSelectable(1);
    message_button = gtk.Button.new();
    message_button.as(gtk.Widget).setHalign(.center);
    message_button.as(gtk.Widget).addCssClass("suggested-action");
    signal(message_button, "clicked", &messageClicked, null);
    box.append(message_text.as(gtk.Widget));
    box.append(message_button.as(gtk.Widget));
    box.append(message_detail.as(gtk.Widget));
    _ = stack.addChild(message_page);
    showMessage("Waiting for herdr…", null, null, null);

    const idle = idleMinutes();
    if (idle > 0) _ = glib.timeoutAdd(60_000, &closeIdleTimer, null);
    return w;
}

fn label(class: [:0]const u8) *gtk.Label {
    const l = gtk.Label.new(null);
    l.setWrap(1);
    l.setMaxWidthChars(64);
    l.setJustify(.center);
    l.as(gtk.Widget).addCssClass(class);
    return l;
}

fn number(key: []const u8, default: f64) f64 {
    return switch (json.get(app.config(), key) orelse return default) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => default,
    };
}
fn idleMinutes() f64 {
    return number("idleViewMinutes", 30);
}

pub fn activeView() ?*gtk.Widget {
    return if (active) |e| e.widget() else null;
}
pub fn activeUri() []const u8 {
    const e = active orelse return "";
    return if (e.view.getUri()) |u| std.mem.span(u) else "";
}
pub fn find(key: []const u8) ?*webkit.WebView {
    return (entryFor(key) orelse return null).view;
}
pub fn activePage() ?*webkit.WebView {
    return if (active) |e| e.view else null;
}
pub fn writeKeys(js: *std.json.Stringify) !void {
    try js.beginArray();
    for (entries.items) |e| try js.write(e.key);
    try js.endArray();
}

fn entryFor(key: []const u8) ?*Entry {
    for (entries.items) |e| if (std.mem.eql(u8, e.key, key)) return e;
    return null;
}

pub fn hasFocus() bool {
    return app.focusIsIn(stack.as(gtk.Widget));
}

// Views.

/// Cookies and VS Code's own state, kept per machine.
fn session(machine: []const u8) !*webkit.Session {
    if (sessions.get(machine)) |s| return s;
    var hash: [32]u8 = undefined;
    var sha: std.crypto.hash.sha2.Sha256 = .init(.{});
    sha.update(if (std.c.getenv("SPACEHERD_DIR")) |d| std.mem.span(d) else "");
    sha.update("\n");
    sha.update(machine);
    sha.final(&hash);
    const id = std.fmt.bytesToHex(hash[0..8].*, .lower);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try std.fmt.allocPrintSentinel(a, "{s}/{s}/vscode/{s}", .{ glib.getUserDataDir(), app.options.app_id, id }, 0);
    const cache = try std.fmt.allocPrintSentinel(a, "{s}/{s}/vscode/{s}", .{ glib.getUserCacheDir(), app.options.app_id, id }, 0);
    // Only for the user: the cookies let a browser into VS Code's server.
    _ = glib.mkdirWithParents(data, 0o700);
    const s = webkit.Session.new(data, cache);
    s.cookies().persist(try std.fmt.allocPrintSentinel(a, "{s}/cookies", .{data}, 0), 1);
    signal(s, "download-started", &downloadStarted, null);
    try sessions.put(gpa, try gpa.dupe(u8, machine), s);
    return s;
}

fn addScript(manager: *webkit.ContentManager, source: [:0]const u8, where: c_int) void {
    const script = webkit.UserScript.new(source, where, 0, null, null);
    defer script.unref();
    manager.addScript(script);
}

fn createView(e: *Entry) !void {
    const settings = webkit.Settings.new();
    defer util.unref(settings);
    settings.setClipboard(1);
    settings.setDeveloperExtras(1);
    settings.setOpenWindows(1); // links; windowOpened sends them to the browser
    // A page kept for going back can hold on to VS Code's storage, and then the
    // next one, for another folder, stays blank.
    settings.setPageCache(0);
    // WebKitGTK 2.52 kills pages whose webviews use Web Locks (WebKit bug
    // 322329), also when this is turned off after the view is made.
    const features = webkit.Settings.allFeatures();
    defer features.unref();
    for (0..features.len()) |i| {
        const f = features.get(i);
        if (std.mem.eql(u8, std.mem.span(f.identifier()), "WebLocksAPI")) settings.setFeature(f, 0);
    }
    const view: *webkit.WebView = @ptrCast(@alignCast(util.g_object_new(
        webkit.WebView.typeOf(),
        "settings",
        settings,
        "network-session",
        try session(e.machine),
        @as(?*anyopaque, null),
    )));
    _ = util.g_object_ref_sink(view);
    e.view = view;
    view.setBackground(&.{ .red = 31.0 / 255.0, .green = 31.0 / 255.0, .blue = 31.0 / 255.0, .alpha = 1 });
    const manager = view.getContentManager();
    _ = manager.register("spaceherd", null);
    signal(manager, "script-message-received::spaceherd", &messageReceived, null);
    // The server's own page while it downloads: black on our dark background.
    addScript(manager, "if (window === top) document.addEventListener('DOMContentLoaded', () => { if (!document.querySelector('script, link')) document.documentElement.style.cssText = 'color:#9e9e9e;font-family:sans-serif'; });", webkit.frames.top);
    addScript(manager, @embedFile("web/anchor.js"), webkit.frames.top);
    addScript(manager, @embedFile("web/drag.js"), webkit.frames.top);
    addScript(manager, @embedFile("web/paste.js"), webkit.frames.all);
    signal(view, "load-changed", &loadChanged, e);
    signal(view, "load-failed", &loadFailed, e);
    signal(view, "decide-policy", &decidePolicy, e);
    signal(view, "create", &windowOpened, e);
    signal(view, "permission-request", &permissionRequest, null);
    signal(view, "web-process-terminated", &processTerminated, e);
}

fn hasSettings() bool {
    const s = json.get(app.config(), "vscodeUserSettings") orelse return false;
    return s == .object and s.object.count() > 0;
}

pub fn show(key: []const u8, machine: []const u8, url: []const u8) !void {
    if (entryFor(key)) |e| if (e.closing or !std.mem.eql(u8, e.url, url)) close(e, true);
    const e = entryFor(key) orelse e: {
        if (!sandboxWorks()) return showMessage(
            "VS Code can't open here: this system blocks WebKit's sandbox.",
            "On Ubuntu, spaceherd needs an AppArmor profile. Copy share/doc/spaceherd/apparmor from its folder to /etc/apparmor.d/spaceherd, restart the computer, and try again.",
            null,
            null,
        );
        const e = try gpa.create(Entry);
        e.* = .{
            .key = try gpa.dupeSentinel(u8, key, 0),
            .machine = try gpa.dupeSentinel(u8, machine, 0),
            .url = try gpa.dupeSentinel(u8, url, 0),
            .view = undefined,
            .last_used = now(),
        };
        try createView(e);
        _ = stack.addChild(e.widget());
        try entries.append(gpa, e);
        if (hasSettings()) {
            e.preparing = true;
            e.view.loadHtml("", e.url);
        } else e.view.loadUri(e.url);
        break :e e;
    };
    leaveActive();
    active = e;
    e.last_used = now();
    bringForward(e.widget());

    const max: usize = @intFromFloat(@max(1, number("maxLiveViews", 4)));
    while (true) {
        var live: usize = 0;
        var oldest: ?*Entry = null;
        for (entries.items) |o| {
            if (o.closing) continue;
            live += 1;
            if (o != e and (oldest == null or o.last_used < oldest.?.last_used)) oldest = o;
        }
        if (live <= max) break;
        close(oldest orelse break, false);
    }
}

/// The space's folder changed in the view itself.
pub fn setUrl(key: []const u8, url: []const u8) !void {
    const e = entryFor(key) orelse return;
    const copy = try gpa.dupeSentinel(u8, url, 0);
    gpa.free(e.url);
    e.url = copy;
}

/// WebKit ends the whole app when it can't start its sandbox, so try first.
fn sandboxWorks() bool {
    const once = struct {
        var works = false;
    };
    if (once.works) return true;
    var status: c_int = 1;
    const ran = glib.spawnCommandLineSync("bwrap --ro-bind / / --unshare-user --unshare-pid --proc /proc --dev /dev true", null, null, &status, null);
    once.works = ran != 0 and status == 0;
    return once.works;
}

pub fn showMessage(text: []const u8, detail: ?[]const u8, button: ?[]const u8, link: ?[]const u8) void {
    setLabel(message_text, text);
    setLabel(message_detail, detail orelse "");
    message_detail.as(gtk.Widget).setVisible(@intFromBool(detail != null));
    if (button) |b| {
        const z = gpa.dupeSentinel(u8, b, 0) catch return;
        defer gpa.free(z);
        message_button.setLabel(z);
    }
    message_button.as(gtk.Widget).setVisible(@intFromBool(button != null));
    if (message_link) |l| gpa.free(l);
    message_link = if (link) |l| gpa.dupeSentinel(u8, l, 0) catch null else null;
    leaveActive();
    active = null;
    bringForward(message_page);
}
fn setLabel(l: *gtk.Label, text: []const u8) void {
    const z = gpa.dupeSentinel(u8, text, 0) catch return;
    defer gpa.free(z);
    l.setText(z);
}
fn messageClicked(_: *gtk.Button, _: ?*anyopaque) callconv(.c) void {
    if (message_link) |l| app.messageLink(l);
}
pub fn shownMessage() []const u8 {
    if (stack.getVisibleChild() != message_page) return "";
    return std.mem.span(message_text.getText());
}

/// No VS Code for this space: herdr has the window to itself.
pub fn hide() void {
    leaveActive();
    active = null;
    stack.setVisibleChild(blank);
}

fn bringForward(w: *gtk.Widget) void {
    const had_focus = hasFocus();
    stack.setVisibleChild(w);
    if (had_focus) _ = w.grabFocus();
}

fn now() i64 {
    return glib.getMonotonicTime();
}
/// Idle time counts from when a view was last on screen.
fn leaveActive() void {
    if (active) |e| e.last_used = now();
}

fn closeIdleTimer(_: ?*anyopaque) callconv(.c) c_int {
    closeIdle(now() - @as(i64, @intFromFloat(idleMinutes() * 60_000_000)));
    return 1;
}
pub fn closeIdle(before: i64) void {
    for (entries.items) |e| if (e != active and e.last_used < before) close(e, false);
}

pub fn closeKey(key: []const u8) void {
    if (entryFor(key)) |e| close(e, false);
}

/// Leaves the page, then drops the view. If VS Code objects (unsaved changes
/// it can't back up) the view stays, unless forced.
fn close(e: *Entry, force: bool) void {
    if (force and !e.force) {
        e.force = true;
        if (std.mem.indexOfScalar(*Entry, entries.items, e)) |i| {
            _ = entries.orderedRemove(i);
            leaving.append(gpa, e) catch {};
        }
        // Longer than close.js waits for unsaved text to be backed up.
        _ = glib.timeoutAdd(8000, &closeTimeout, e.ref());
    }
    if (e.closing) return;
    e.closing = true;
    call(e, close_js ++ "\nreturn prepareToClose();", &.{}, &prepared, null);
}
fn prepared(e: *Entry, result: ?*webkit.Value, _: ?*anyopaque) void {
    if (e.gone) return;
    if (isFalse(result) and !e.force) {
        log.info("[{s}] kept open: VS Code has unsaved changes", .{e.key});
        e.closing = false;
        return;
    }
    e.view.loadUri(empty_page);
}
fn closeTimeout(data: ?*anyopaque) callconv(.c) c_int {
    const e: *Entry = @ptrCast(@alignCast(data));
    closed(e);
    e.unref();
    return 0;
}
fn closed(e: *Entry) void {
    if (!e.closing or e.gone) return;
    e.gone = true;
    if (active == e) active = null;
    _ = util.disconnect(e.view, e);
    stack.remove(e.widget());
    if (std.mem.indexOfScalar(*Entry, leaving.items, e)) |i| _ = leaving.swapRemove(i);
    if (std.mem.indexOfScalar(*Entry, entries.items, e)) |i| {
        _ = entries.orderedRemove(i);
        app.viewClosed(e.key);
    }
    e.unref();
    checkAllClosed();
}
fn checkAllClosed() void {
    if (entries.items.len + leaving.items.len > 0) return;
    if (all_closed) |done| {
        all_closed = null;
        done();
    }
}
pub fn closeAll(done: *const fn () void) void {
    all_closed = done;
    while (entries.items.len > 0) close(entries.items[entries.items.len - 1], true);
    checkAllClosed();
}

pub fn reload() void {
    if (active) |e| e.view.reload();
}
pub fn openInspector() void {
    if (active) |e| e.view.getInspector().show();
}

// Pages.

const Argument = struct { name: [:0]const u8, value: [:0]const u8 };
const Done = *const fn (*Entry, ?*webkit.Value, ?*anyopaque) void;
const Call = struct { entry: *Entry, done: Done, data: ?*anyopaque };

/// Runs an async function's body in the page. `done` gets null when it failed.
fn call(e: *Entry, body: []const u8, arguments: []const Argument, done: Done, data: ?*anyopaque) void {
    const c = gpa.create(Call) catch return;
    c.* = .{ .entry = e.ref(), .done = done, .data = data };
    const dict = glib.VariantDict.new(null);
    defer dict.unref();
    for (arguments) |a| dict.insertValue(a.name, glib.Variant.newString(a.value));
    e.view.callAsync(body.ptr, @intCast(body.len), dict.end(), null, null, null, &callDone, c);
}
fn callDone(view: *webkit.WebView, result: *gio.AsyncResult, data: ?*anyopaque) callconv(.c) void {
    const c: *Call = @ptrCast(@alignCast(data));
    defer gpa.destroy(c);
    defer c.entry.unref();
    var err: ?*glib.Error = null;
    const value = view.callAsyncFinish(result, &err);
    defer if (value) |v| util.unref(v);
    if (err) |x| {
        log.debug("[{s}] page script: {s}", .{ c.entry.key, x.f_message orelse "" });
        x.free();
    }
    c.done(c.entry, value, c.data);
}
fn isTrue(v: ?*webkit.Value) bool {
    const x = v orelse return false;
    return x.isBoolean() != 0 and x.toBoolean() != 0;
}
fn isFalse(v: ?*webkit.Value) bool {
    const x = v orelse return false;
    return x.isBoolean() != 0 and x.toBoolean() == 0;
}

const Open = struct { key: [:0]u8, target: [:0]u8, deadline: i64 };

/// Opens "/path:line:column" once the space's VS Code is up. The first load
/// can reload once for its settings, which ends the script: try again.
pub fn open(key: []const u8, target: []const u8) !void {
    const o = try gpa.create(Open);
    o.* = .{ .key = try gpa.dupeSentinel(u8, key, 0), .target = try gpa.dupeSentinel(u8, target, 0), .deadline = now() + 30_000_000 };
    _ = tryOpen(o);
}
fn tryOpen(data: ?*anyopaque) callconv(.c) c_int {
    const o: *Open = @ptrCast(@alignCast(data));
    if (entryFor(o.key)) |e| if (e.view.isLoading() == 0 and !e.preparing and !e.closing) {
        call(e, quick_open_js ++ "\nreturn quickOpen(target);", &.{.{ .name = "target", .value = o.target }}, &opened, o);
        return 0;
    };
    openAgain(o);
    return 0;
}
fn openAgain(o: *Open) void {
    if (now() < o.deadline) {
        _ = glib.timeoutAdd(250, &tryOpen, o);
        return;
    }
    freeOpen(o);
}
fn freeOpen(o: *Open) void {
    gpa.free(o.key);
    gpa.free(o.target);
    gpa.destroy(o);
}
fn opened(e: *Entry, result: ?*webkit.Value, data: ?*anyopaque) void {
    const o: *Open = @ptrCast(@alignCast(data));
    if (result == null) return openAgain(o);
    if (active == e) app.focus(e.widget());
    freeOpen(o);
}

fn applySettings(e: *Entry, comptime create: bool) void {
    const s = json.get(app.config(), "vscodeUserSettings") orelse return;
    const text = json.write(gpa, s) catch return;
    defer gpa.free(text);
    const z = gpa.dupeSentinel(u8, text, 0) catch return;
    defer gpa.free(z);
    const body = settings_js ++ "\nreturn applySettings(JSON.parse(settings), " ++ (if (create) "true" else "false") ++ ");";
    call(e, body, &.{.{ .name = "settings", .value = z }}, if (create) &settingsReady else &settingsChecked, null);
}
fn settingsReady(e: *Entry, result: ?*webkit.Value, _: ?*anyopaque) void {
    if (result == null) log.warn("[{s}] VS Code user settings weren't written before it loaded", .{e.key});
    if (!e.closing) e.view.loadUri(e.url);
}
fn settingsChecked(e: *Entry, result: ?*webkit.Value, _: ?*anyopaque) void {
    // Left properly, so that its extension host doesn't stay behind.
    if (isTrue(result) and !e.closing) call(e, close_js ++ "\nreturn prepareToClose();", &.{}, &reloadNow, null);
}
fn reloadNow(e: *Entry, _: ?*webkit.Value, _: ?*anyopaque) void {
    if (!e.closing) e.view.reload();
}

fn loadChanged(view: *webkit.WebView, event: c_int, e: *Entry) callconv(.c) void {
    if (event != webkit.load_finished) return;
    if (e.closing) {
        const uri = view.getUri() orelse return;
        // Not from inside the view's own signal.
        if (std.mem.eql(u8, std.mem.span(uri), empty_page)) _ = glib.idleAdd(&closeTimeout, e.ref());
        return;
    }
    if (!e.preparing) if (view.getUri()) |uri| app.viewMoved(e.key, e.url, std.mem.span(uri));
    if (!hasSettings()) return;
    if (e.preparing) {
        e.preparing = false;
        applySettings(e, true);
    } else applySettings(e, false);
}

fn loadFailed(_: *webkit.WebView, _: c_int, _: [*:0]const u8, err: *glib.Error, e: *Entry) callconv(.c) c_int {
    // 102 and 302: we or the page moved on to something else.
    if (err.f_code == 102 or err.f_code == 302 or e.closing) return 1;
    log.warn("[{s}] VS Code didn't load: {s}. Trying again.", .{ e.key, err.f_message orelse "" });
    _ = glib.timeoutAdd(2000, &loadAgain, e.ref());
    return 1;
}
fn loadAgain(data: ?*anyopaque) callconv(.c) c_int {
    const e: *Entry = @ptrCast(@alignCast(data));
    if (!e.closing) e.view.loadUri(e.url);
    e.unref();
    return 0;
}

fn processTerminated(_: *webkit.WebView, reason: c_int, e: *Entry) callconv(.c) void {
    log.warn("[{s}] VS Code's page ended ({d}); loading it again", .{ e.key, reason });
    _ = glib.timeoutAdd(200, if (e.closing) &closeTimeout else &loadAgain, e.ref());
}

fn messageReceived(_: *webkit.ContentManager, value: *webkit.Value, _: ?*anyopaque) callconv(.c) void {
    const s = value.toString();
    defer glib.free(s);
    if (dragged) |d| gpa.free(d);
    dragged = if (s[0] == 0) null else gpa.dupeSentinel(u8, std.mem.span(s), 0) catch null;
}

// Links, permissions and downloads.

/// window.open, which VS Code uses for links.
fn windowOpened(_: *webkit.WebView, action: *webkit.Navigation, e: *Entry) callconv(.c) ?*gtk.Widget {
    follow(std.mem.span(action.request().uri()), e);
    return null;
}

fn decidePolicy(_: *webkit.WebView, decision: *webkit.Decision, kind: c_int, e: *Entry) callconv(.c) c_int {
    if (kind == webkit.policy.response) {
        if (decision.isSupported() != 0) return 0;
        decision.download();
        return 1;
    }
    const uri = std.mem.span(decision.navigation().request().uri());
    if (kind == webkit.policy.navigation) {
        const scheme = uri[0 .. std.mem.indexOfScalar(u8, uri, ':') orelse 0];
        for ([_][]const u8{ "http", "https", "about", "blob", "data" }) |s| if (std.mem.eql(u8, scheme, s)) return 0;
    }
    follow(uri, e);
    decision.ignore();
    return 1;
}

fn follow(uri: [:0]const u8, e: *Entry) void {
    for ([_][]const u8{ "http://", "https://", "mailto:" }) |s| if (std.mem.startsWith(u8, uri, s)) return app.openExternal(uri);
    // From spaceherd's VS Code extension (src/vscode-extension): Open
    // Containing Folder.
    const prefix = "spaceherd://reveal?path=";
    if (!std.mem.startsWith(u8, uri, prefix)) return;
    const path = g_uri_unescape_string(uri[prefix.len..].ptr, null) orelse return;
    defer glib.free(path);
    if (path[0] != '/') return;
    for (json.items(app.config(), "machines")) |m| {
        const id = json.str(m, "id") orelse continue;
        if (!std.mem.eql(u8, id, e.machine)) continue;
        if (!std.mem.eql(u8, json.str(m, "type") orelse "", "ssh")) return app.reveal(path);
    }
    var buf: [2048]u8 = undefined;
    const detail = std.fmt.bufPrintSentinel(&buf, "{s} is on {s}. This computer's file manager can only show its own files.", .{ path, e.machine }, 0) catch return;
    app.alert("That file is on another computer", detail, null, null);
}

fn permissionRequest(_: *webkit.WebView, request: *webkit.Permission, _: ?*anyopaque) callconv(.c) c_int {
    // Pasting from VS Code's menus reads the clipboard through this.
    if (std.mem.eql(u8, util.typeName(request), "WebKitClipboardPermissionRequest")) request.allow() else request.deny();
    return 1;
}

fn downloadStarted(_: *webkit.Session, download: *webkit.Download, _: ?*anyopaque) callconv(.c) void {
    signal(download, "decide-destination", &decideDestination, null);
}
fn decideDestination(download: *webkit.Download, name: [*:0]const u8, _: ?*anyopaque) callconv(.c) c_int {
    const dialog = gtk.FileDialog.new();
    defer util.unref(dialog);
    dialog.setInitialName(name);
    dialog.save(app.window(), null, &saveChosen, util.ref(download));
    return 1;
}
fn saveChosen(source: ?*gobject.Object, result: *gio.AsyncResult, data: ?*anyopaque) callconv(.c) void {
    const download: *webkit.Download = @ptrCast(@alignCast(data));
    defer util.unref(download);
    const dialog: *gtk.FileDialog = @ptrCast(@alignCast(source));
    var err: ?*glib.Error = null;
    const file = dialog.saveFinish(result, &err) orelse {
        if (err) |x| x.free();
        return download.cancel();
    };
    defer util.unref(file);
    const path = file.getPath() orelse return download.cancel();
    defer glib.free(path);
    // The dialog asked about replacing.
    download.setAllowOverwrite(1);
    download.setDestination(path);
}

extern fn g_uri_unescape_string([*:0]const u8, ?[*:0]const u8) ?[*:0]u8;

/// For the tests: where the page starts.
pub fn origin() [2]f64 {
    return app.onSurface(stack.as(gtk.Widget), 0, 0);
}

/// For the tests: runs `body` in a view's page.
pub fn evaluate(key: ?[]const u8, body: []const u8, done: Done, data: ?*anyopaque) bool {
    const e = (if (key) |k| entryFor(k) else active) orelse return false;
    call(e, body, &.{}, done, data);
    return true;
}
