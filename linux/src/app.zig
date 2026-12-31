//! Spaceherd for Linux: the window with herdr on the left and VS Code on the
//! right, the menu, and what the core asks for. herdr runs in the terminal
//! widget of Ghostty's GTK app, which calls the `pub fn`s under "Ghostty's
//! hooks" (see ghostty-1.4.0.patch).
const std = @import("std");
const adw = @import("adw");
const gdk = @import("gdk");
const gio = @import("gio");
const glib = @import("glib");
const glibunix = @import("glibunix");
const gobject = @import("gobject");
const graphene = @import("graphene");
const gtk = @import("gtk");
const apprt = @import("../../../apprt.zig");
const global = @import("../../../global.zig");
const input = @import("../../../input.zig");
const terminal = @import("../../../terminal/main.zig");
const CoreConfig = @import("../../../config.zig").Config;
const Application = @import("../class/application.zig").Application;
const Surface = @import("../class/surface.zig").Surface;
const widgetSurfaceScale = @import("../scale.zig").widgetSurfaceScale;
const core = @import("spaceherd-core");
const json = core.json;
const code_views = @import("code_views.zig");
const testing = @import("testing.zig");
const util = @import("util.zig");
const signal = util.signal;
pub const options = @import("options.zig");

const log = std.log.scoped(.spaceherd);
const gpa = std.heap.c_allocator;

var runtime: ?*core.Runtime = null;
var application: *Application = undefined;
var win: ?*adw.ApplicationWindow = null;
var toolbar: *adw.ToolbarView = undefined;
var paned: *gtk.Paned = undefined;
var terminal_box: *gtk.Overlay = undefined;
var exited_label: *gtk.Label = undefined;
var surface: ?*Surface = null;
var toggle_action: *gio.SimpleAction = undefined;
var quitting = false;
var update_menu: *gio.Menu = undefined;
var update_action: *gio.SimpleAction = undefined;
var update_ready = false;

// Ghostty's hooks.

/// The user's Ghostty config between our defaults and what herdr needs.
pub fn loadConfig(alloc: std.mem.Allocator) !CoreConfig {
    if (runtime == null) try startCore();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var c = try CoreConfig.default(alloc);
    errdefer c.deinit();
    // Ghostty's own keys are for tabs, splits and windows, which herdr has.
    try loadLines(&c, alloc, &.{
        "--keybind=clear",
        "--keybind=ctrl+shift+c=copy_to_clipboard",
        "--keybind=ctrl+insert=copy_to_clipboard",
        "--keybind=ctrl+shift+v=paste_from_clipboard",
        "--keybind=shift+insert=paste_from_selection",
        "--keybind=ctrl+shift+comma=reload_config",
    });
    if (options.testing) {
        if (std.c.getenv("TEST_GHOSTTY_CONFIG")) |f| try c.loadFile(alloc, std.mem.span(f));
    } else if (try hasGhosttyConfig(a)) try c.loadDefaultFiles(alloc);
    try c.loadRecursiveFiles(alloc);

    var lines: std.ArrayList([]const u8) = .empty;
    try lines.appendSlice(a, &.{
        // herdr is the only program: no other command, title or typed input.
        "--initial-command=",                      "--input=",                         "--title=",
        "--shell-integration=none",                "--term=xterm-256color",            "--wait-after-command=true",
        "--clipboard-read=deny",                   "--clipboard-write=allow",          "--clipboard-paste-protection=false",
        // One window of our own, with our own ID.
        "--class=",                                "--x11-instance-name=",             "--gtk-single-instance=true",
        "--initial-window=true",                   "--quit-after-last-window-closed=true", "--quit-after-last-window-closed-delay=",
        "--resize-overlay=never",                  "--right-click-action=ignore",
    });
    // Only what the user set: otherwise Ghostty's own config counts.
    const t = json.get(try userConfig(a), "terminal");
    if (core.text.nonEmpty(json.str(t, "fontFamily"))) |families| {
        try lines.append(a, "--font-family=");
        var it = std.mem.splitScalar(u8, families, ',');
        while (it.next()) |f| try lines.append(a, try std.mem.concat(a, u8, &.{ "--font-family=", std.mem.trim(u8, f, " \"'") }));
    }
    if (json.get(t, "fontSize")) |size| switch (size) {
        .integer => |n| try lines.append(a, try std.fmt.allocPrint(a, "--font-size={d}", .{n})),
        .float => |n| try lines.append(a, try std.fmt.allocPrint(a, "--font-size={d}", .{n})),
        else => {},
    };
    try loadLines(&c, alloc, lines.items);
    try c.finalize();
    return c;
}

const Lines = struct {
    items: []const []const u8,
    pub fn next(l: *Lines) ?[]const u8 {
        if (l.items.len == 0) return null;
        defer l.items = l.items[1..];
        return l.items[0];
    }
};
fn loadLines(c: *CoreConfig, alloc: std.mem.Allocator, lines: []const []const u8) !void {
    var it: Lines = .{ .items = lines };
    try c.loadIter(alloc, &it);
}

/// Ghostty would write a template for someone who doesn't use it.
fn hasGhosttyConfig(a: std.mem.Allocator) !bool {
    for ([_][]const u8{ "config", "config.ghostty" }) |name| {
        const path = try std.fmt.allocPrintSentinel(a, "{s}/ghostty/{s}", .{ glib.getUserConfigDir(), name }, 0);
        if (std.c.access(path, 0) == 0) return true;
    }
    return false;
}

fn configPath(a: std.mem.Allocator) ![:0]const u8 {
    if (std.c.getenv("SPACEHERD_DIR")) |d| if (d[0] != 0) return std.fmt.allocPrintSentinel(a, "{s}/config.json", .{d}, 0);
    return std.fmt.allocPrintSentinel(a, "{s}/config.json", .{runtime.?.shared_dir}, 0);
}
fn userConfig(a: std.mem.Allocator) !?json.Value {
    const r = runtime.?;
    const text = std.Io.Dir.cwd().readFileAlloc(r.io, try configPath(a), a, .limited(16 << 20)) catch return null;
    return json.parse(a, text) catch null;
}

fn startCore() !void {
    // Opened from a herdr pane: herdr must not think it runs inside itself.
    for ([_][:0]const u8{ "ENV", "PANE_ID", "TAB_ID", "WORKSPACE_ID", "SOCKET_PATH", "CLIENT_SOCKET_PATH", "SESSION", "BIN_PATH", "STARTUP_CWD" }) |name| {
        var buf: [40]u8 = undefined;
        _ = unsetenv(try std.fmt.bufPrintSentinel(&buf, "HERDR_{s}", .{name}, 0));
    }
    const environ: std.process.Environ = .{ .block = .{ .slice = std.mem.span(std.c.environ) } };
    const r = try core.Runtime.create(gpa, environ, &wakeup, null);
    runtime = r;
    // herdr gets the login shell's PATH: Ghostty passes on our environment.
    for (r.env.keys(), r.env.values()) |k, v| {
        const kz = try gpa.dupeSentinel(u8, k, 0);
        defer gpa.free(kz);
        const vz = try gpa.dupeSentinel(u8, v, 0);
        defer gpa.free(vz);
        _ = setenv(kz, vz, 1);
    }
    global.syncEnviron();
}
extern fn setenv([*:0]const u8, [*:0]const u8, c_int) c_int;
extern fn unsetenv([*:0]const u8) c_int;

/// The app was started, or started again while it runs.
pub fn activate(a: *Application) void {
    if (win) |w| return w.as(gtk.Window).present();
    application = a;
    build();
}

/// What the terminal or its keys ask for. Null leaves it to Ghostty.
pub fn perform(comptime action: apprt.Action.Key, value: apprt.Action.Value(action)) ?bool {
    switch (action) {
        .set_title => {
            const r = runtime orelse return true;
            r.lock();
            defer r.unlock();
            check(r.core.onTitle(value.title));
        },
        .ring_bell => {
            const r = runtime orelse return true;
            r.lock();
            defer r.unlock();
            check(r.core.onBell());
        },
        .desktop_notification => notified(value.title, value.body),
        .open_url => {
            const url = gpa.dupeSentinel(u8, value.url, 0) catch return true;
            defer gpa.free(url);
            openExternal(url);
        },
        .show_child_exited => exited_label.as(gtk.Widget).setVisible(1),
        .mouse_shape => {
            wanted_shape = value;
            if (!over_link) if (surface) |s| s.setMouseShape(value);
        },
        .render => {
            scheduleAppearance();
            return null;
        },
        .toggle_fullscreen => toggleFullscreen(),
        .toggle_maximize => if (win) |w| {
            const g = w.as(gtk.Window);
            if (g.isMaximized() != 0) g.unmaximize() else g.maximize();
        },
        .quit, .close_window, .close_all_windows => quit(),
        // Between an old terminal and its replacement there are none.
        .quit_timer => {},
        // herdr has its own tabs, splits and windows.
        .new_window,
        .new_tab,
        .new_split,
        .close_tab,
        .goto_split,
        .goto_tab,
        .goto_window,
        .move_tab,
        .move_tab_to_new_window,
        .resize_split,
        .equalize_splits,
        .toggle_split_zoom,
        .toggle_tab_overview,
        .toggle_quick_terminal,
        .toggle_window_decorations,
        .toggle_command_palette,
        .inspector,
        .prompt_title,
        .set_tab_title,
        .set_window_title,
        => return false,
        else => return null,
    }
    return true;
}

fn check(result: anyerror!void) void {
    result catch |err| log.err("core: {t}", .{err});
}

fn notified(title: []const u8, body: []const u8) void {
    const r = runtime orelse return;
    const code: u32 = if (title.len == 0) 9 else 777;
    const payload = if (title.len == 0) gpa.dupe(u8, body) else std.fmt.allocPrint(gpa, "notify;{s};{s}", .{ title, body });
    const text = payload catch return;
    defer gpa.free(text);
    r.lock();
    defer r.unlock();
    check(r.core.onOsc(code, text));
}

// The window.

const css =
    \\.spaceherd headerbar { min-height: 36px; box-shadow: none; }
    \\.spaceherd paned > separator { min-width: 5px; background: #2b2b2b; }
    \\.spaceherd.light paned > separator { background: #d9d9d9; }
    \\.spaceherd paned > separator:hover, .spaceherd paned > separator:active { background: #0078d4; }
    \\.spaceherd-vscode { background: #1f1f1f; }
    \\.spaceherd-message { color: #9e9e9e; }
    \\.spaceherd-detail { color: #7a7a7a; font-size: smaller; }
    \\.spaceherd-exited { background: #333333; color: white; padding: 4px 8px; font-family: monospace; }
;

fn build() void {
    const w = adw.ApplicationWindow.new(application.as(gtk.Application));
    win = w;
    const window_ = w.as(gtk.Window);
    window_.setTitle("spaceherd");
    window_.setIconName(options.app_id);
    window_.setDefaultSize(1680, 1000);
    w.as(gtk.Widget).setSizeRequest(480, 300);
    w.as(gtk.Widget).addCssClass("spaceherd");
    signal(w, "close-request", &closeRequested, null);
    signal(w, "notify::is-active", &activeChanged, null);
    signal(w, "notify::fullscreened", &fullscreenChanged, null);

    const provider = gtk.CssProvider.new();
    provider.loadFromString(css);
    gtk.StyleContext.addProviderForDisplay(gdk.Display.getDefault().?, provider.as(gtk.StyleProvider), gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 5);

    exited_label = gtk.Label.new("herdr exited. Press any key to reattach.");
    const label = exited_label.as(gtk.Widget);
    label.addCssClass("spaceherd-exited");
    label.setHalign(.start);
    label.setValign(.end);
    label.setMarginStart(12);
    label.setMarginBottom(12);
    label.setVisible(0);
    terminal_box = gtk.Overlay.new();
    terminal_box.addOverlay(label);
    // A side of the paned without any width is hidden, and loses the keyboard.
    terminal_box.as(gtk.Widget).setSizeRequest(120, 60);
    watchTerminal(terminal_box.as(gtk.Widget));

    paned = gtk.Paned.new(.horizontal);
    paned.setWideHandle(1);
    paned.setStartChild(terminal_box.as(gtk.Widget));
    paned.setEndChild(code_views.init());
    paned.setShrinkStartChild(0);
    paned.setShrinkEndChild(0);
    paned.getEndChild().?.setSizeRequest(120, 60);
    paned.getEndChild().?.setVisible(0);
    signal(paned, "notify::position", &dividerMoved, null);
    signal(paned, "notify::max-position", &widthChanged, null);
    ratio = startRatio();

    const button = gtk.MenuButton.new();
    button.setIconName("open-menu-symbolic");
    button.setMenuModel(buildMenu().as(gio.MenuModel));
    // Not in the way of the keyboard focus, which stays with herdr or VS Code.
    button.as(gtk.Widget).setFocusOnClick(0);
    button.as(gtk.Widget).setCanFocus(0);
    button.setPrimary(0);
    const header = adw.HeaderBar.new();
    header.packEnd(button.as(gtk.Widget));
    toolbar = adw.ToolbarView.new();
    toolbar.addTopBar(header.as(gtk.Widget));
    toolbar.setContent(paned.as(gtk.Widget));
    w.setContent(toolbar.as(gtk.Widget));

    const keys = gtk.EventControllerKey.new();
    keys.as(gtk.EventController).setPropagationPhase(.capture);
    signal(keys, "key-pressed", &keyPressed, null);
    signal(keys, "modifiers", &modifiersChanged, null);
    w.as(gtk.Widget).addController(keys.as(gtk.EventController));

    const activate_space = gio.SimpleAction.new("activate-space", glib.VariantType.new("(ss)"));
    signal(activate_space, "activate", &notificationClicked, null);
    application.as(gio.ActionMap).addAction(activate_space.as(gio.Action));
    _ = glibunix.signalAdd(@backingInt(std.posix.SIG.TERM), &terminated, null);

    attach();
    if (options.testing) testing.start();
    const r = runtime.?;
    r.start() catch |err| log.err("starting the core: {t}", .{err});
    startUpdates(r) catch |err| log.err("updates: {t}", .{err});
    window_.present();
}

pub fn window() ?*gtk.Window {
    return if (win) |w| w.as(gtk.Window) else null;
}

/// Starts herdr, at first and after it ended.
fn attach() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const command = herdrCommand(a) catch return;
    const new = Surface.new(.{
        .command = .{ .direct = command },
        .shell_integration = .none,
        .working_directory = a.dupeSentinel(u8, runtime.?.home, 0) catch return,
        .title = null,
    });
    _ = gobject.Object.bindProperty(application.as(gobject.Object), "config", new.as(gobject.Object), "config", .{ .sync_create = true });
    signal(new, "close-request", &terminalClosed, null);
    signal(new, "init", &terminalStarted, null);
    const take_focus = surface == null or terminalFocused();
    surface = new;
    exited_label.as(gtk.Widget).setVisible(0);
    terminal_box.setChild(new.as(gtk.Widget)); // drops the old one
    if (take_focus) new.grabFocus();
}

/// Not `.shell`: on Linux, Ghostty 1.4.0 reads that after freeing it.
fn herdrCommand(a: std.mem.Allocator) ![]const [:0]const u8 {
    const herdr = json.get(config(), "herdr");
    var args: std.ArrayList([:0]const u8) = .empty;
    try args.append(a, try a.dupeSentinel(u8, json.str(herdr, "command") orelse "herdr", 0));
    for (try json.strings(a, herdr, "args")) |arg| try args.append(a, try a.dupeSentinel(u8, arg, 0));
    return args.items;
}

fn terminalStarted(_: *Surface, _: ?*anyopaque) callconv(.c) void {
    const steps = fontSteps();
    if (steps > 0) bind(.{ .increase_font_size = @floatFromInt(steps) });
    if (steps < 0) bind(.{ .decrease_font_size = @floatFromInt(-steps) });
}

/// A key was pressed after herdr ended.
fn terminalClosed(s: *Surface, _: ?*anyopaque) callconv(.c) void {
    const c = s.core() orelse return;
    if (!c.child_exited or s != surface) return;
    // Not from inside the old terminal's key handler.
    soon(&reattach);
}
fn reattach(_: ?*anyopaque) callconv(.c) c_int {
    if (exited_label.as(gtk.Widget).getVisible() != 0 and !quitting) attach();
    return 0;
}
pub fn herdrExited() bool {
    return exited_label.as(gtk.Widget).getVisible() != 0;
}

pub fn currentSurface() ?*Surface {
    return surface;
}

// The divider.

pub var ratio: f64 = 0.42;
/// The paned's range when `ratio` was last applied: a change of the position
/// at the same range is the user's.
var known_range: c_int = 0;
var applying = false;
var ratio_save: c_uint = 0;

fn clamp(r: f64) f64 {
    return @min(0.85, @max(0.15, r));
}
fn startRatio() f64 {
    const r = runtime.?;
    r.lock();
    defer r.unlock();
    for ([_]?json.Value{ json.get(r.core.state.data, "terminalWidth"), json.get(r.core.config, "terminalWidth") }) |v| switch (v orelse continue) {
        .float => |f| return clamp(f),
        .integer => |i| return clamp(@floatFromInt(i)),
        else => {},
    };
    return 0.42;
}
fn range() c_int {
    var v: c_int = 0;
    paned.as(gobject.Object).get("max-position", &v, @as(?*anyopaque, null));
    return v;
}
fn applyRatio(_: ?*anyopaque) callconv(.c) c_int {
    known_range = range();
    applying = true;
    defer applying = false;
    paned.setPosition(@intFromFloat(@round(ratio * @as(f64, @floatFromInt(paned.as(gtk.Widget).getWidth())))));
    return 0;
}
fn widthChanged(_: *gtk.Paned, _: *gobject.ParamSpec, _: ?*anyopaque) callconv(.c) void {
    // The paned is being laid out right now.
    _ = glib.idleAddFull(glib.PRIORITY_HIGH_IDLE, &applyRatio, null, null);
}
fn dividerMoved(_: *gtk.Paned, _: *gobject.ParamSpec, _: ?*anyopaque) callconv(.c) void {
    if (applying or known_range == 0 or range() != known_range or !vscodeShown()) return;
    const width: f64 = @floatFromInt(paned.as(gtk.Widget).getWidth());
    const wanted = @as(f64, @floatFromInt(paned.getPosition())) / width;
    ratio = clamp(wanted);
    if (ratio != wanted) _ = applyRatio(null);
    if (ratio_save != 0) _ = glib.Source.remove(ratio_save);
    ratio_save = glib.timeoutAdd(300, &saveRatio, null);
}
fn saveRatio(_: ?*anyopaque) callconv(.c) c_int {
    ratio_save = 0;
    setState("terminalWidth", .{ .float = ratio });
    return 0;
}
fn setState(key: []const u8, value: json.Value) void {
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    check(r.core.state.setTop(key, value));
}
pub fn vscodeShown() bool {
    return paned.getEndChild().?.getVisible() != 0;
}

/// For the tests: a point of a widget on the window's surface, which has
/// margins for a shadow around the window.
pub fn onSurface(w: *gtk.Widget, x: f32, y: f32) [2]f64 {
    const p: graphene.Point = .{ .f_x = x, .f_y = y };
    var q: graphene.Point = p;
    _ = w.computePoint(win.?.as(gtk.Widget), &p, &q);
    var dx: f64 = 0;
    var dy: f64 = 0;
    win.?.as(gtk.Native).getSurfaceTransform(&dx, &dy);
    return .{ q.f_x + dx, q.f_y + dy };
}
pub fn divider() [2]f64 {
    return onSurface(paned.as(gtk.Widget), @floatFromInt(paned.getPosition() + 3), 300);
}

// Events from the core.

pub fn config() json.Value {
    return runtime.?.core.config;
}

var awake: std.atomic.Value(bool) = .init(false);
fn wakeup(_: ?*anyopaque) callconv(.c) void {
    if (!awake.swap(true, .acq_rel)) _ = glib.idleAddFull(glib.PRIORITY_DEFAULT, &readEvents, null, null);
}
fn readEvents(_: ?*anyopaque) callconv(.c) c_int {
    awake.store(false, .release);
    while (runtime) |r| {
        // Not r.unlock(): that would wake us again.
        r.lock();
        const e = r.core.nextEvent();
        r.core.lock.unlock(r.io);
        const text = e orelse break;
        defer gpa.free(text);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const v = json.parse(arena.allocator(), text) catch continue;
        handle(arena.allocator(), v) catch |err| log.err("{s}: {t}", .{ text, err });
    }
    return 0;
}

fn handle(a: std.mem.Allocator, e: json.Value) !void {
    if (quitting) return;
    const Event = enum { layout, title, hide, message, show, view_url, close, open_file, open_url, notify, badge, bounce, code_command, update, update_message, quit };
    const name = json.str(e, "event") orelse return;
    const s = struct {
        fn s(v: json.Value, key: []const u8) []const u8 {
            return json.str(v, key) orelse "";
        }
    }.s;
    switch (std.meta.stringToEnum(Event, name) orelse return log.warn("unknown event {s}", .{name})) {
        .layout => {
            const open = json.boolean(e, "open");
            if (!open and code_views.hasFocus()) focusTerminal();
            if (open and !vscodeShown()) _ = applyRatio(null); // before the first layout
            paned.getEndChild().?.setVisible(@intFromBool(open));
            if (open) _ = glib.idleAdd(&applyRatio, null);
            toggle_action.setState(glib.Variant.newBoolean(@intFromBool(open)));
        },
        .title => win.?.as(gtk.Window).setTitle(try a.dupeSentinel(u8, s(e, "title"), 0)),
        .hide => code_views.hide(),
        .message => {
            const b = json.get(e, "button");
            code_views.showMessage(s(e, "text"), json.str(e, "detail"), json.str(b, "label"), json.str(b, "link"));
        },
        .show => try code_views.show(s(e, "key"), s(e, "machine"), s(e, "url")),
        .view_url => try code_views.setUrl(s(e, "key"), s(e, "url")),
        .close => code_views.closeKey(s(e, "key")),
        .open_file => {
            try code_views.open(s(e, "key"), s(e, "target"));
            focusVSCode();
        },
        .open_url => openExternal(try a.dupeSentinel(u8, s(e, "url"), 0)),
        .notify => try notify(a, s(e, "title"), s(e, "body"), json.str(e, "machine"), json.str(e, "workspace")),
        .badge => {
            badge = json.int(e, "count") orelse 0;
            launcher(a, false);
        },
        .bounce => launcher(a, true),
        .update => showUpdate(a, s(e, "status"), s(e, "version")),
        .update_message => {
            const restart = json.boolean(e, "restart");
            alert(try a.dupeSentinel(u8, s(e, "text"), 0), try a.dupeSentinel(u8, s(e, "detail"), 0), if (restart) "Restart" else null, if (restart) &restartToUpdate else null);
        },
        .quit => quit(),
        .code_command => {
            const installed = json.boolean(e, "installed");
            alert(
                if (installed) "Installed the ‘code’ command" else "Uninstalled the ‘code’ command",
                try std.mem.concatWithSentinel(a, u8, &.{
                    s(e, "result"),
                    if (installed) "\n\nNew shells have it. In shells that are already open, run: source ~/.bashrc (or ~/.zshrc)." else "\n\nShells that are already open keep it until they're restarted.",
                }, 0),
                null,
                null,
            );
        },
    }
}

pub fn viewClosed(key: []const u8) void {
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    r.core.viewClosed(key);
}
pub fn viewMoved(key: []const u8, from: []const u8, to: []const u8) void {
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    r.core.viewMoved(key, from, to) catch |err| log.warn("the folder opened in VS Code wasn't kept: {t}", .{err});
}
pub fn messageLink(link: []const u8) void {
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    check(r.core.onMessageLink(link));
}

// Updates: the .deb looks for them, a build from source doesn't.

fn startUpdates(r: *core.Runtime) !void {
    const url = if (options.testing) std.c.getenv("TEST_UPDATE_URL") else null;
    if (!options.updates and url == null) return;
    const program = glib.fileReadLink("/proc/self/exe", null) orelse return error.NoProgram;
    defer glib.free(program);
    var o: core.updates.Options = .{ .version = options.version, .target = std.mem.span(program) };
    if (url) |u| {
        o.url = std.mem.span(u);
        o.key = std.mem.span(std.c.getenv("TEST_UPDATE_KEY") orelse "");
        o.first_check_ms = 500;
    }
    try core.updates.Updates.start(r, o);
}
fn showUpdate(a: std.mem.Allocator, status: []const u8, version: []const u8) void {
    const Status = enum { idle, checking, available, downloading, ready };
    const now = std.meta.stringToEnum(Status, status) orelse .idle;
    update_ready = now == .ready;
    const label = switch (now) {
        .idle => "Check for Updates…",
        .checking => "Checking for Updates…",
        .available => std.fmt.allocPrintSentinel(a, "Update to Spaceherd {s}…", .{version}, 0) catch return,
        .downloading => std.fmt.allocPrintSentinel(a, "Downloading {s}…", .{version}, 0) catch return,
        .ready => std.fmt.allocPrintSentinel(a, "Restart to Update to {s}", .{version}, 0) catch return,
    };
    update_menu.removeAll();
    update_menu.append(label, "win.update");
    update_action.setEnabled(@intFromBool(now != .checking and now != .downloading));
}
fn update() void {
    if (update_ready) return restartToUpdate();
    if (runtime) |r| if (r.updates) |u| u.check();
}
fn restartToUpdate() void {
    if (runtime) |r| if (r.updates) |u| u.restart();
}
/// For the tests: what the menu says.
pub fn updateLabel(a: std.mem.Allocator) []const u8 {
    const v = update_menu.as(gio.MenuModel).getItemAttributeValue(0, "label", null) orelse return "";
    defer v.unref();
    return a.dupe(u8, std.mem.span(v.getString(null))) catch "";
}

// Notifications and the dock.

pub var badge: i64 = 0;

fn notify(a: std.mem.Allocator, title: []const u8, body: []const u8, machine: ?[]const u8, workspace: ?[]const u8) !void {
    if (options.testing) testing.note("notify {s} | {s} | {s} {s}", .{ title, body, machine orelse "", workspace orelse "" });
    const n = gio.Notification.new(try a.dupeSentinel(u8, title, 0));
    defer util.unref(n);
    n.setBody(try a.dupeSentinel(u8, body, 0));
    var children = [_]*glib.Variant{
        glib.Variant.newString(try a.dupeSentinel(u8, machine orelse "", 0)),
        glib.Variant.newString(try a.dupeSentinel(u8, workspace orelse "", 0)),
    };
    n.setDefaultActionAndTargetValue("app.activate-space", glib.Variant.newTuple(&children, children.len));
    var id_buf: [32]u8 = undefined;
    const id = try std.fmt.bufPrintSentinel(&id_buf, "{d}", .{glib.getMonotonicTime()}, 0);
    application.as(gio.Application).sendNotification(id, n);
}
fn notificationClicked(_: *gio.SimpleAction, target: ?*glib.Variant, _: ?*anyopaque) callconv(.c) void {
    const t = target orelse return;
    const machine = t.getChildValue(0);
    defer machine.unref();
    const workspace = t.getChildValue(1);
    defer workspace.unref();
    clickedNotification(std.mem.span(machine.getString(null)), std.mem.span(workspace.getString(null)));
}
pub fn clickedNotification(machine: []const u8, workspace: []const u8) void {
    if (window()) |w| w.present();
    const r = runtime orelse return;
    if (workspace.len > 0) {
        r.lock();
        defer r.unlock();
        check(r.core.activate(machine, workspace));
    }
    focusTerminal();
}

/// The count on the dock icon, and asking for attention: Ubuntu's dock and
/// others take both from this D-Bus signal.
fn launcher(a: std.mem.Allocator, urgent: bool) void {
    const bus = application.as(gio.Application).getDbusConnection() orelse return;
    const text = std.fmt.allocPrintSentinel(a, "('application://{s}.desktop', {{'count': <int64 {d}>, 'count-visible': <{}>, 'urgent': <{}>}})", .{ options.app_id, badge, badge > 0, urgent }, 0) catch return;
    const v = glib.Variant.parse(null, text, null, null, null) orelse return;
    _ = bus.emitSignal(null, "/com/canonical/unity/launcherentry/1", "com.canonical.Unity.LauncherEntry", "Update", v, null);
}

fn activeChanged(_: *gtk.Window, _: *gobject.ParamSpec, _: ?*anyopaque) callconv(.c) void {
    const r = runtime orelse return;
    const w = window() orelse return;
    r.lock();
    defer r.unlock();
    r.core.focused = w.isActive() != 0;
}

// Focus and keys.

pub fn focusIsIn(ancestor: *gtk.Widget) bool {
    const w = window() orelse return false;
    const f = w.getFocus() orelse return false;
    return f == ancestor or f.isAncestor(ancestor) != 0;
}
pub fn terminalFocused() bool {
    return focusIsIn(terminal_box.as(gtk.Widget));
}
pub fn focus(w: *gtk.Widget) void {
    _ = w.grabFocus();
}
fn focusTerminal() void {
    if (surface) |s| s.grabFocus();
}
fn focusVSCode() void {
    if (code_views.activeView()) |v| focus(v);
}

fn codeOf(keycode: c_uint) []const u8 {
    for (input.keycodes.entries) |e| if (e.native == keycode) return e.code;
    return "";
}

/// Before the focused side sees a key. spaceherd's own always work. From
/// herdr, some go to VS Code, as from VS Code's own terminal.
fn keyPressed(controller: *gtk.EventControllerKey, _: c_uint, keycode: c_uint, state: gdk.ModifierType, _: ?*anyopaque) callconv(.c) c_int {
    const code = codeOf(keycode);
    const mods: core.text.Mods = .{ .ctrl = state.control_mask, .alt = state.alt_mask, .shift = state.shift_mask, .cmd = state.super_mask };
    const is = struct {
        fn is(x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, x, y);
        }
    }.is;
    if (mods.ctrl and mods.cmd and !mods.alt and !mods.shift) {
        if (is(code, "ArrowLeft")) return did(focusTerminal());
        if (is(code, "ArrowRight")) return did(focusVSCode());
    }
    if (mods.ctrl and mods.alt and mods.shift and !mods.cmd and is(code, "KeyE")) return did(toggleVSCode());
    if (mods.ctrl and !mods.alt and !mods.shift and !mods.cmd and is(code, "KeyQ")) return did(quit());
    if (!mods.ctrl and !mods.alt and !mods.shift and !mods.cmd and is(code, "F11")) return did(toggleFullscreen());
    if (!terminalFocused()) return 0;
    if (mods.ctrl and !mods.alt and !mods.cmd) {
        if (is(code, "Equal")) return did(zoom(1));
        if (is(code, "Minus") and !mods.shift) return did(zoom(-1));
        if (is(code, "Digit0") and !mods.shift) return did(zoom(0));
    }
    const page = code_views.activeView() orelse return 0;
    if (!core.text.forwardsToVSCode(code, mods, .linux)) return 0;
    focus(page);
    _ = controller.forward(page);
    return 1;
}
fn did(_: void) c_int {
    return 1;
}

pub fn bind(action: input.Binding.Action) void {
    const c = (surface orelse return).core() orelse return;
    _ = c.performBindingAction(action) catch |err| log.warn("{t}", .{err});
}

/// Steps from the configured font size are remembered.
fn fontSteps() i64 {
    const r = runtime orelse return 0;
    r.lock();
    defer r.unlock();
    return std.math.clamp(json.int(r.core.state.data, "fontSteps") orelse 0, -7, 27);
}
fn zoom(step: i64) void {
    const old = fontSteps();
    const new = if (step == 0) 0 else std.math.clamp(old + step, -7, 27);
    if (new != old) setState("fontSteps", .{ .integer = new });
    if (step == 0) bind(.reset_font_size) else if (new > old) bind(.{ .increase_font_size = 1 }) else if (new < old) bind(.{ .decrease_font_size = 1 });
}

fn toggleFullscreen() void {
    const w = window() orelse return;
    if (w.isFullscreen() != 0) w.unfullscreen() else w.fullscreen();
}
fn fullscreenChanged(w: *gtk.Window, _: *gobject.ParamSpec, _: ?*anyopaque) callconv(.c) void {
    toolbar.setRevealTopBars(@intFromBool(w.isFullscreen() == 0));
}

// Links and drops in the terminal.

fn watchTerminal(w: *gtk.Widget) void {
    const click = gtk.GestureClick.new();
    click.as(gtk.GestureSingle).setButton(0);
    click.as(gtk.EventController).setPropagationPhase(.capture);
    signal(click, "pressed", &terminalPressed, null);
    w.addController(click.as(gtk.EventController));

    const motion = gtk.EventControllerMotion.new();
    motion.as(gtk.EventController).setPropagationPhase(.capture);
    signal(motion, "motion", &terminalMotion, null);
    signal(motion, "leave", &terminalLeft, null);
    w.addController(motion.as(gtk.EventController));

    const target = gtk.DropTarget.new(gobject.ext.types.invalid, .{ .copy = true, .move = true });
    var types = [_]usize{ gdk.FileList.getGObjectType(), gobject.ext.types.string };
    target.setGtypes(&types, types.len);
    target.as(gtk.EventController).setPropagationPhase(.capture);
    signal(target, "drop", &terminalDrop, null);
    w.addController(target.as(gtk.EventController));
}

fn terminalPressed(click: *gtk.GestureClick, _: c_int, x: f64, y: f64, _: ?*anyopaque) callconv(.c) void {
    // Ghostty swallows a click that only moves the focus. Here it acts too.
    if (!terminalFocused()) focusTerminal();
    if (click.as(gtk.GestureSingle).getCurrentButton() != 1) return;
    // herdr takes the mouse, so Ghostty never looks for links itself.
    const mods = click.as(gtk.EventController).getCurrentEventState();
    if (!mods.control_mask) return;
    const link = linkAt(x, y) orelse return;
    defer gpa.free(link);
    _ = click.as(gtk.Gesture).setState(.claimed);
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    check(r.core.openLink(link));
}

const no_pointer = -1.0;
var pointer = [2]f64{ no_pointer, no_pointer };
var over_link = false;
var wanted_shape: terminal.MouseShape = .default;

fn terminalMotion(c: *gtk.EventControllerMotion, x: f64, y: f64, _: ?*anyopaque) callconv(.c) void {
    pointer = .{ x, y };
    updateLink(c.as(gtk.EventController).getCurrentEventState().control_mask);
}
fn terminalLeft(_: *gtk.EventControllerMotion, _: ?*anyopaque) callconv(.c) void {
    pointer = .{ no_pointer, no_pointer };
    updateLink(false);
}
fn modifiersChanged(_: *gtk.EventControllerKey, state: gdk.ModifierType, _: ?*anyopaque) callconv(.c) c_int {
    updateLink(state.control_mask);
    return 0;
}
/// With Ctrl held, the hand cursor shows over a link.
fn updateLink(ctrl: bool) void {
    const link = if (ctrl and pointer[0] >= 0) linkAt(pointer[0], pointer[1]) else null;
    defer if (link) |l| gpa.free(l);
    if ((link != null) == over_link) return;
    over_link = link != null;
    if (surface) |s| s.setMouseShape(if (over_link) .pointer else wanted_shape);
}

/// The link at a point of the terminal's widget.
fn linkAt(x: f64, y: f64) ?[]u8 {
    const s = surface orelse return null;
    const c = s.core() orelse return null;
    const scale = widgetSurfaceScale(s.as(gtk.Widget));
    const size = c.size;
    const col = @floor((x * scale - @as(f64, @floatFromInt(size.padding.left))) / @as(f64, @floatFromInt(size.cell.width)));
    const row = @floor((y * scale - @as(f64, @floatFromInt(size.padding.top))) / @as(f64, @floatFromInt(size.cell.height)));
    const grid = size.grid();
    if (col < 0 or row < 0 or col >= @as(f64, @floatFromInt(grid.columns)) or row >= @as(f64, @floatFromInt(grid.rows))) return null;
    return linkAtCell(@intFromFloat(col), @intFromFloat(row));
}
pub fn linkAtCell(x: u32, y: u32) ?[]u8 {
    const c = (surface orelse return null).core() orelse return null;
    const grid = c.size.grid();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    c.renderer_state.mutex.lockUncancelable(global.io());
    defer c.renderer_state.mutex.unlock(global.io());
    const found = core.text.linkAt(arena.allocator(), .{ .context = c.renderer_state.terminal, .read = &readRow }, grid.columns, grid.rows, x, y) catch return null;
    return gpa.dupe(u8, found orelse return null) catch null;
}
/// The first character of each cell of a row.
pub fn readRow(context: ?*anyopaque, y: u32, cells: [*]u32) callconv(.c) bool {
    const t: *terminal.Terminal = @ptrCast(@alignCast(context));
    if (y >= t.rows) return false;
    for (0..t.cols) |x| {
        const cell = t.screens.active.pages.getCell(.{ .viewport = .{ .x = @intCast(x), .y = y } });
        cells[x] = if (cell) |c| c.cell.codepoint() else 0;
    }
    return true;
}

/// Files become paths for the focused pane. The ones from VS Code are on the
/// machine herdr shows, the others on this computer.
fn terminalDrop(target: *gtk.DropTarget, value: *gobject.Value, _: f64, _: f64, _: ?*anyopaque) callconv(.c) c_int {
    const from_vscode = if (target.getCurrentDrop()) |d| d.getDrag() != null else false;
    var files: std.ArrayList([]const u8) = .empty;
    defer {
        for (files.items) |f| gpa.free(f);
        files.deinit(gpa);
    }
    var text: []const u8 = "";
    if (gobject.typeCheckValueHolds(value, gdk.FileList.getGObjectType()) != 0) {
        const list: *gdk.FileList = @ptrCast(@alignCast(value.getBoxed() orelse return 0));
        const first: ?*glib.SList = list.getFiles();
        defer if (first) |f| f.free();
        var item = first;
        while (item) |i| : (item = i.f_next) {
            const file: *gio.File = @ptrCast(@alignCast(i.f_data orelse continue));
            const path = file.getPath() orelse continue;
            defer glib.free(path);
            files.append(gpa, gpa.dupe(u8, std.mem.span(path)) catch continue) catch {};
        }
    } else if (value.getString()) |s| text = std.mem.span(s);
    return @intFromBool(drop(from_vscode, text, files.items));
}
pub fn drop(from_vscode: bool, text: []const u8, files: []const []const u8) bool {
    const r = runtime orelse return false;
    const c = (surface orelse return false).core() orelse return false;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const resources: []const u8 = if (from_vscode) code_views.dragged orelse "" else "";
    const pastes = pastes: {
        r.lock();
        defer r.unlock();
        break :pastes r.core.drop(arena.allocator(), resources, text, if (from_vscode) &.{} else files) catch return false;
    };
    if (pastes.len == 0) return false;
    focusTerminal();
    for (pastes) |p| c.textCallback(p) catch |err| log.warn("drop: {t}", .{err});
    return true;
}

// Appearance: the window follows herdr's theme rather than the system's.

var appearance_timer: c_uint = 0;
pub var is_dark = true;

fn scheduleAppearance() void {
    if (appearance_timer == 0 and win != null) appearance_timer = glib.timeoutAdd(500, &matchAppearance, null);
}
fn matchAppearance(_: ?*anyopaque) callconv(.c) c_int {
    appearance_timer = 0;
    const dark = looksDark() orelse return 0;
    const w = win orelse return 0;
    if (dark == is_dark) return 0;
    is_dark = dark;
    if (dark) w.as(gtk.Widget).removeCssClass("light") else w.as(gtk.Widget).addCssClass("light");
    adw.StyleManager.getDefault().setColorScheme(if (dark) .force_dark else .force_light);
    return 0;
}
/// From the backgrounds herdr draws. Cells on the default background don't
/// count: a light herdr theme paints its own.
fn looksDark() ?bool {
    const c = (surface orelse return null).core() orelse return null;
    c.renderer_state.mutex.lockUncancelable(global.io());
    defer c.renderer_state.mutex.unlock(global.io());
    const t = c.renderer_state.terminal;
    var dark: u32 = 0;
    var light: u32 = 0;
    var y: u32 = 0;
    while (y < t.rows) : (y += 2) {
        var x: u32 = 0;
        while (x < t.cols) : (x += 4) {
            const cell = t.screens.active.pages.getCell(.{ .viewport = .{ .x = @intCast(x), .y = y } }) orelse continue;
            const style = cell.style();
            if (style.flags.inverse) continue;
            const bg = style.bg(cell.cell, &t.colors.palette.current) orelse continue;
            if (0.299 * @as(f32, @floatFromInt(bg.r)) + 0.587 * @as(f32, @floatFromInt(bg.g)) + 0.114 * @as(f32, @floatFromInt(bg.b)) < 128) dark += 1 else light += 1;
        }
    }
    return light <= dark;
}

/// Ghostty themes that differ in light and dark mode follow the system, not
/// the window: the desktop says which through a portal.
pub fn startStyle(a: *Application) void {
    application = a;
    adw.StyleManager.getDefault().setColorScheme(.force_dark);
    setTerminalScheme(0);
    const bus = a.as(gio.Application).getDbusConnection() orelse return;
    _ = bus.signalSubscribe("org.freedesktop.portal.Desktop", "org.freedesktop.portal.Settings", "SettingChanged", "/org/freedesktop/portal/desktop", "org.freedesktop.appearance", .{}, &schemeChanged, null, null);
    bus.call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "Read", glib.Variant.parse(null, "('org.freedesktop.appearance', 'color-scheme')", null, null, null), null, .{}, 5000, null, &schemeRead, null);
}
fn schemeRead(source: ?*gobject.Object, result: *gio.AsyncResult, _: ?*anyopaque) callconv(.c) void {
    const bus: *gio.DBusConnection = @ptrCast(@alignCast(source));
    var err: ?*glib.Error = null;
    const v = bus.callFinish(result, &err) orelse {
        if (err) |e| e.free();
        return;
    };
    defer v.unref();
    readScheme(v, 0);
}
fn schemeChanged(_: *gio.DBusConnection, _: ?[*:0]const u8, _: [*:0]const u8, _: [*:0]const u8, _: [*:0]const u8, v: *glib.Variant, _: ?*anyopaque) callconv(.c) void {
    const key = v.getChildValue(1);
    defer key.unref();
    if (std.mem.eql(u8, std.mem.span(key.getString(null)), "color-scheme")) readScheme(v, 2);
}
fn readScheme(tuple: *glib.Variant, index: usize) void {
    var v = tuple.getChildValue(index);
    while (std.mem.eql(u8, std.mem.span(v.getTypeString()), "v")) {
        const inner = v.getVariant();
        v.unref();
        v = inner;
    }
    defer v.unref();
    if (std.mem.eql(u8, std.mem.span(v.getTypeString()), "u")) setTerminalScheme(v.getUint32());
}
/// 0: no preference, 1: dark, 2: light.
fn setTerminalScheme(preference: u32) void {
    const scheme: apprt.ColorScheme = if (preference == 2) .light else .dark;
    const c = application.core();
    c.colorSchemeEvent(application.rt(), scheme) catch |err| log.warn("{t}", .{err});
    for (c.surfaces.items) |s| s.core().colorSchemeCallback(scheme) catch |err| log.warn("{t}", .{err});
}

// Quitting.

fn closeRequested(_: *gtk.Window, _: ?*anyopaque) callconv(.c) c_int {
    quit();
    return 1;
}
fn terminated(_: ?*anyopaque) callconv(.c) c_int {
    quit();
    return 0;
}
pub fn quit() void {
    if (quitting) return;
    quitting = true;
    // Lets VS Code save first.
    code_views.closeAll(&closeWindow);
}
/// Not when idle: a slow computer that keeps drawing never is.
fn soon(f: *const fn (?*anyopaque) callconv(.c) c_int) void {
    _ = glib.idleAddFull(glib.PRIORITY_DEFAULT, f, null, null);
}
fn closeWindow() void {
    soon(&closeWindowNow);
}
fn closeWindowNow(_: ?*anyopaque) callconv(.c) c_int {
    if (ratio_save != 0) {
        _ = glib.Source.remove(ratio_save);
        _ = saveRatio(null);
    }
    if (appearance_timer != 0) _ = glib.Source.remove(appearance_timer);
    appearance_timer = 0;
    surface = null;
    terminal_box.setChild(null); // herdr's client ends; its spaces keep running
    if (runtime) |r| {
        runtime = null;
        r.destroy();
    }
    // Ghostty's loop ends with the last window.
    if (win) |w| {
        win = null;
        w.as(gtk.Window).destroy();
    }
    return 0;
}

// The menu.

const Item = struct { [:0]const u8, [:0]const u8, ?[:0]const u8, *const fn () void };
const sections = [_][]const Item{
    &.{
        .{ "Focus Terminal", "focus-terminal", "<Control><Super>Left", &focusTerminal },
        .{ "Focus VS Code", "focus-vscode", "<Control><Super>Right", &focusVSCode },
    },
    &.{
        .{ "VS Code for This Space", "toggle-vscode", "<Control><Alt><Shift>e", &toggleVSCode },
        .{ "Pin VS Code Folder to Focused Pane", "repin", null, &repin },
        .{ "Reload VS Code View", "reload-vscode", null, &code_views.reload },
        .{ "VS Code Developer Tools", "inspector", null, &code_views.openInspector },
    },
    &.{
        .{ "Copy", "copy", "<Control><Shift>c", &copy },
        .{ "Paste", "paste", "<Control><Shift>v", &paste },
        .{ "Full Screen", "fullscreen", "F11", &toggleFullscreen },
    },
    &.{
        .{ "Open Config File", "open-config", null, &openConfig },
        .{ "Install ‘code’ Command in herdr Panes…", "install-code", null, &installCode },
        .{ "Uninstall ‘code’ Command", "uninstall-code", null, &uninstallCode },
        .{ "Create Desktop Entry", "desktop-entry", null, &createDesktopEntry },
    },
    &.{.{ "Quit", "quit", "<Control>q", &quit }},
};

fn buildMenu() *gio.Menu {
    const menu = gio.Menu.new();
    const map = win.?.as(gio.ActionMap);
    for (sections) |section| {
        const m = gio.Menu.new();
        for (section) |i| {
            const title, const name, const accel, const run = i;
            if (std.mem.eql(u8, name, "desktop-entry") and hasDesktopEntry()) continue;
            var buf: [40]u8 = undefined;
            const item = gio.MenuItem.new(title, std.fmt.bufPrintSentinel(&buf, "win.{s}", .{name}, 0) catch unreachable);
            // Only shown: keyPressed and the terminal handle the keys.
            if (accel) |k| item.setAttributeValue("accel", glib.Variant.newString(k));
            m.appendItem(item);
            const is_toggle = std.mem.eql(u8, name, "toggle-vscode");
            const action = if (is_toggle) gio.SimpleAction.newStateful(name, null, glib.Variant.newBoolean(0)) else gio.SimpleAction.new(name, null);
            if (is_toggle) toggle_action = action;
            signal(action, "activate", &menuChosen, @constCast(@ptrCast(run)));
            map.addAction(action.as(gio.Action));
        }
        menu.appendSection(null, m.as(gio.MenuModel));
    }
    update_menu = gio.Menu.new();
    update_action = gio.SimpleAction.new("update", null);
    signal(update_action, "activate", &menuChosen, @constCast(@ptrCast(&update)));
    map.addAction(update_action.as(gio.Action));
    if (options.updates or options.testing) {
        update_menu.append("Check for Updates…", "win.update");
        menu.insertSection(sections.len - 1, null, update_menu.as(gio.MenuModel));
    }
    return menu;
}
fn menuChosen(_: *gio.SimpleAction, _: ?*glib.Variant, data: ?*anyopaque) callconv(.c) void {
    const run: *const fn () void = @ptrCast(@alignCast(data));
    run();
}

fn toggleVSCode() void {
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    check(r.core.toggleVSCode());
}
fn repin() void {
    const r = runtime orelse return;
    r.lock();
    defer r.unlock();
    check(r.core.repinToFocusedPane());
}
fn copy() void {
    if (terminalFocused()) return bind(.{ .copy_to_clipboard = .mixed });
    if (window().?.getFocus()) |f| _ = f.activateAction("clipboard.copy", null);
}
fn paste() void {
    if (terminalFocused()) return bind(.paste_from_clipboard);
    if (window().?.getFocus()) |f| _ = f.activateAction("clipboard.paste", null);
}
fn openConfig() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const file = gio.File.newForPath(configPath(arena.allocator()) catch return);
    defer util.unref(file);
    const l = gtk.FileLauncher.new(file);
    defer util.unref(l);
    l.launch(window(), null, null, null);
}
fn installCode() void {
    alert(
        "Make ‘code’ in herdr panes open files in spaceherd?",
        "Adds a marked ‘code’ function to ~/.zshrc and ~/.bashrc on this computer and your SSH machines.\n\nIn a herdr pane, ‘code file.ts’ then opens the file in that space's VS Code; elsewhere ‘code’ works as before. Uninstall removes the block again.",
        "Install",
        &installCodeNow,
    );
}
fn installCodeNow() void {
    if (runtime) |r| check(r.codeCommand(true));
}
fn uninstallCode() void {
    if (runtime) |r| check(r.codeCommand(false));
}

/// A dialog on the window. With `action` it asks, and `done` runs on yes.
pub fn alert(message: [:0]const u8, detail: [:0]const u8, action: ?[:0]const u8, done: ?*const fn () void) void {
    if (options.testing) testing.note("alert {s} | {s}", .{ message, detail });
    const d = adw.AlertDialog.new(message, detail);
    d.addResponse("close", if (action == null) "OK" else "Cancel");
    if (action) |a| {
        d.addResponse("yes", a);
        d.setResponseAppearance("yes", .suggested);
        d.setDefaultResponse("yes");
        signal(d, "response", &answered, @constCast(@ptrCast(done.?)));
    }
    d.as(adw.Dialog).present(if (win) |w| w.as(gtk.Widget) else null);
}
fn answered(_: *adw.AlertDialog, response: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
    const done: *const fn () void = @ptrCast(@alignCast(data));
    if (std.mem.eql(u8, std.mem.span(response), "yes")) done();
}

pub fn openExternal(uri: [:0]const u8) void {
    if (options.testing) return testing.note("open {s}", .{uri});
    const l = gtk.UriLauncher.new(uri);
    defer util.unref(l);
    l.launch(window(), null, null, null);
}
pub fn reveal(path: [*:0]const u8) void {
    if (options.testing) return testing.note("reveal {s}", .{path});
    const file = gio.File.newForPath(path);
    defer util.unref(file);
    const l = gtk.FileLauncher.new(file);
    defer util.unref(l);
    l.openContainingFolder(window(), null, null, null);
}

// The desktop entry: desktops find the window's icon and name through a file
// named after the app's ID. Packages install one.

fn hasDesktopEntry() bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const name = options.app_id ++ ".desktop";
    const user = std.fmt.bufPrintSentinel(&buf, "{s}/applications/" ++ name, .{glib.getUserDataDir()}, 0) catch return false;
    if (std.c.access(user, 0) == 0) return true;
    const dirs: [*:null]const ?[*:0]const u8 = @ptrCast(glib.getSystemDataDirs());
    var i: usize = 0;
    while (dirs[i]) |d| : (i += 1) {
        const path = std.fmt.bufPrintSentinel(&buf, "{s}/applications/" ++ name, .{d}, 0) catch continue;
        if (std.c.access(path, 0) == 0) return true;
    }
    return false;
}
fn createDesktopEntry() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const path = writeDesktopEntry(arena.allocator()) catch |err| {
        const text = std.fmt.allocPrintSentinel(arena.allocator(), "{t}", .{err}, 0) catch return;
        return alert("Could not create the desktop entry", text, null, null);
    };
    const text = std.fmt.allocPrintSentinel(arena.allocator(), "{s}\n\nRestart " ++ options.name ++ " for its icon to show in the dock.", .{path}, 0) catch return;
    alert("Added " ++ options.name ++ " to your applications.", text, null, null);
}
fn writeDesktopEntry(a: std.mem.Allocator) ![]const u8 {
    const io = runtime.?.io;
    const cwd = std.Io.Dir.cwd();
    const data = std.mem.span(glib.getUserDataDir());
    const icons = try std.fmt.allocPrint(a, "{s}/icons/hicolor/512x512/apps", .{data});
    try cwd.createDirPath(io, icons);
    try cwd.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/" ++ options.app_id ++ ".png", .{icons}), .data = @embedFile("icon.png") });
    var exe: [std.fs.max_path_bytes]u8 = undefined;
    const len = std.c.readlink("/proc/self/exe", &exe, exe.len);
    if (len <= 0) return error.NoProgramPath;
    const apps = try std.fmt.allocPrint(a, "{s}/applications", .{data});
    try cwd.createDirPath(io, apps);
    const path = try std.fmt.allocPrint(a, "{s}/" ++ options.app_id ++ ".desktop", .{apps});
    try cwd.writeFile(io, .{ .sub_path = path, .data = try std.fmt.allocPrint(a,
        \\[Desktop Entry]
        \\Type=Application
        \\Name={s}
        \\Comment=herdr on the left, VS Code on the right, switching together
        \\Exec="{s}"
        \\Icon={s}
        \\StartupWMClass={s}
        \\Terminal=false
        \\Categories=Development;
        \\DBusActivatable=false
        \\
    , .{ options.name, exe[0..@intCast(len)], options.app_id, options.app_id }) });
    return path;
}
