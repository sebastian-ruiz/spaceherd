//! What spaceherd knows and decides: which space herdr is showing, which VS
//! Code view belongs to it, and which agents need attention. The app sends in
//! what happens (herdr's window title, clicks, menu items), machine.zig sends
//! in what the machines report, and the results come out as JSON events.
//!
//! Nothing here blocks or talks to the network. Every function that takes a
//! *Core needs `lock` held; machine.zig and capi.zig take it.
const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const json = @import("json.zig");
const Value = json.Value;
const text = @import("text.zig");
const State = @import("config.zig").State;

/// At startup herdr restores its session and may pass through several spaces
/// before it rests on one. Until one has held this long, herdr shows alone.
const settle_ms = 1000;
/// How long `spaceherd open` waits for herdr to switch to the pane's space.
const switch_ms = 3000;
pub const download_link = "spaceherd://download-code-cli";

pub const Machine = struct {
    core: *Core,
    /// Holds `id` and `def`, for the machine's life.
    arena: std.heap.ArenaAllocator,
    id: []const u8,
    def: Value,
    ssh: bool,
    port: i64,
    /// Lower case, from the config, herdr, and SSH.
    hostnames: std.ArrayList([]const u8) = .empty,
    home: ?[]const u8 = null,
    token: ?[]const u8 = null,

    snapshot: ?std.json.Parsed(Value) = null,
    /// herdr's focused workspace: newer than the snapshot after a focus event.
    focused: ?[]u8 = null,
    last_focus_at: i64 = 0,
    /// Agent status by pane id.
    statuses: std.array_hash_map.String([]const u8) = .empty,
    /// The last `spaceherd open` requests, which are seen more than once.
    open_ids: std.ArrayList([]const u8) = .empty,

    vscode: enum { starting, ready, failed } = .starting,
    /// What starting VS Code is doing now, shown while waiting for it.
    status: []u8 = &.{},
    failure: ?Failure = null,

    /// Requests for the machine's herdr, sent by machine.zig.
    requests: std.ArrayList(Request) = .empty,
    wake: std.Io.Event = .unset,
    /// Set when the user asked to download VS Code's CLI.
    download: std.Io.Event = .unset,

    pub const Failure = struct { message: []const u8, no_code: ?NoCode = null };
    pub const NoCode = struct { host: []const u8, hint: []const u8 };
    pub const Request = struct { method: []const u8, params: []const u8 };

    pub fn deinit(m: *Machine) void {
        const gpa = m.core.gpa;
        for (m.hostnames.items) |h| gpa.free(h);
        m.hostnames.deinit(gpa);
        if (m.snapshot) |s| s.deinit();
        if (m.focused) |f| gpa.free(f);
        if (m.home) |h| gpa.free(h);
        if (m.token) |t| gpa.free(t);
        gpa.free(m.status);
        m.clearFailure();
        for (m.requests.items) |r| gpa.free(r.params);
        m.requests.deinit(gpa);
        for (m.open_ids.items) |i| gpa.free(i);
        m.open_ids.deinit(gpa);
        for (m.statuses.keys(), m.statuses.values()) |k, v| {
            gpa.free(k);
            gpa.free(v);
        }
        m.statuses.deinit(gpa);
        m.arena.deinit();
        gpa.destroy(m);
    }

    fn clearFailure(m: *Machine) void {
        const f = m.failure orelse return;
        m.core.gpa.free(f.message);
        if (f.no_code) |n| {
            m.core.gpa.free(n.host);
            m.core.gpa.free(n.hint);
        }
        m.failure = null;
    }

    fn setFocused(m: *Machine, id: ?[]const u8) !void {
        const new = if (id) |i| try m.core.gpa.dupe(u8, i) else null;
        if (m.focused) |f| m.core.gpa.free(f);
        m.focused = new;
    }

    pub fn setToken(m: *Machine, token: []const u8) !void {
        const new = try m.core.gpa.dupe(u8, token);
        if (m.token) |t| m.core.gpa.free(t);
        m.token = new;
    }

    pub fn setHome(m: *Machine, home: []const u8) !void {
        const new = try m.core.gpa.dupe(u8, home);
        if (m.home) |h| m.core.gpa.free(h);
        m.home = new;
    }

    pub fn setStatus(m: *Machine, comptime fmt: []const u8, args: anytype) !void {
        const new = try std.fmt.allocPrint(m.core.gpa, fmt, args);
        m.core.gpa.free(m.status);
        m.status = new;
        try m.core.machineChanged(m);
    }

    /// VS Code's server is being started again after a failure.
    pub fn resetVSCode(m: *Machine) void {
        m.clearFailure();
        m.vscode = .starting;
    }

    pub fn vscodeReady(m: *Machine) !void {
        m.clearFailure();
        m.vscode = .ready;
        try m.core.machineChanged(m);
    }

    pub fn vscodeFailed(m: *Machine, message: []const u8, no_code: ?NoCode) !void {
        const gpa = m.core.gpa;
        const f: Failure = .{
            .message = try gpa.dupe(u8, message),
            .no_code = if (no_code) |n| .{ .host = try gpa.dupe(u8, n.host), .hint = try gpa.dupe(u8, n.hint) } else null,
        };
        m.clearFailure();
        m.failure = f;
        m.vscode = .failed;
        try m.core.machineChanged(m);
    }

    /// Queues a request for the machine's herdr; the answer isn't needed.
    pub fn request(m: *Machine, method: []const u8, params: anytype) !void {
        const p = try json.write(m.core.gpa, params);
        errdefer m.core.gpa.free(p);
        try m.requests.append(m.core.gpa, .{ .method = method, .params = p });
        m.wake.set(m.core.io);
    }

    fn focusedPane(m: *const Machine) ?Value {
        const snap = m.snapshot orelse return null;
        return findBy(json.items(snap.value, "panes"), "pane_id", json.str(snap.value, "focused_pane_id") orelse return null);
    }
};

fn findBy(list: []const Value, key: []const u8, id: []const u8) ?Value {
    for (list) |v| if (mem.eql(u8, json.str(v, key) orelse continue, id)) return v;
    return null;
}

fn paneFolder(pane: ?Value) ?[]const u8 {
    return text.nonEmpty(json.str(pane, "foreground_cwd")) orelse text.nonEmpty(json.str(pane, "cwd"));
}

const Space = struct { machine: *Machine, snapshot: Value, workspace: Value, id: []const u8, label: []const u8, key: []const u8 };
const Resolved = union(enum) { space: Space, message: []const u8 };

pub const Core = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    /// Merged config.json; stays the same for the core's life.
    config: Value,
    state: State,
    machines: std.ArrayList(*Machine) = .empty,
    events: std.ArrayList([]u8) = .empty,
    /// Added to the local ports SSH machines are forwarded to. The Electron app
    /// uses the ports themselves, and both can run at the same time.
    ssh_port_offset: i64 = 0,
    /// Milliseconds since 1970; set by a test, otherwise the real time.
    test_clock: ?i64 = null,
    /// Set when a deadline changes, for the timer task.
    timer: std.Io.Event = .unset,

    host: ?[]u8 = null,
    /// What is shown now, to notice changes; null forces an update.
    current: ?[]u8 = null,
    settled: bool = false,
    settling: ?[]u8 = null,
    settle_at: ?i64 = null,
    /// The machine whose VS Code the shown space is waiting for.
    waiting: ?*Machine = null,
    /// Spaces the app has a view for.
    live: std.array_hash_map.String(void) = .empty,
    opening: ?Opening = null,
    badge: usize = 0,
    /// Whether spaceherd is the focused app, for notifications.
    focused: bool = true,

    const Opening = struct { key: []const u8, kind: u8, path: []const u8, cwd: ?[]const u8, deadline: i64 };

    pub fn deinit(c: *Core) void {
        const gpa = c.gpa;
        for (c.machines.items) |m| m.deinit();
        c.machines.deinit(gpa);
        for (c.events.items) |e| gpa.free(e);
        c.events.deinit(gpa);
        for (c.live.keys()) |k| gpa.free(k);
        c.live.deinit(gpa);
        for ([_]?[]u8{ c.host, c.current, c.settling }) |s| if (s) |x| gpa.free(x);
        c.clearOpening();
        c.state.deinit();
    }

    pub fn now(c: *const Core) i64 {
        return c.test_clock orelse std.Io.Clock.real.now(c.io).toMilliseconds();
    }

    fn emit(c: *Core, event: anytype) !void {
        const e = try json.write(c.gpa, event);
        errdefer c.gpa.free(e);
        try c.events.append(c.gpa, e);
    }

    /// The next event, owned by the caller (free with `gpa`).
    pub fn nextEvent(c: *Core) ?[]u8 {
        if (c.events.items.len == 0) return null;
        return c.events.orderedRemove(0);
    }

    // Machines

    /// `def` is a machine from the config or herdr's saved list.
    pub fn addMachine(c: *Core, def: Value) !*Machine {
        const m = try c.gpa.create(Machine);
        errdefer c.gpa.destroy(m);
        m.* = .{ .core = c, .arena = .init(c.gpa), .id = undefined, .def = undefined, .ssh = undefined, .port = undefined };
        errdefer m.arena.deinit();
        const a = m.arena.allocator();
        const encoded = try json.write(a, def);
        m.def = try json.parse(a, encoded);
        m.id = json.str(m.def, "id") orelse "";
        m.ssh = mem.eql(u8, json.str(m.def, "type") orelse "", "ssh");
        m.port = json.int(m.def, "vscodePort") orelse 47800;
        if (m.ssh) m.port += c.ssh_port_offset;
        for (json.items(m.def, "hostnames")) |h| if (h == .string) try c.addHostname(m, h.string);
        // An SSH machine's hostname is learned on connecting, and remembered
        // so the title matches the machine at startup.
        if (c.state.get("machineHostnames", m.id)) |list| if (list == .array) {
            for (list.array.items) |h| if (h == .string) try c.addHostname(m, h.string);
        };
        try c.machines.append(c.gpa, m);
        return m;
    }

    fn addHostname(c: *Core, m: *Machine, name: []const u8) !void {
        const h = try std.ascii.allocLowerString(c.gpa, name);
        for (m.hostnames.items) |x| if (mem.eql(u8, x, h)) return c.gpa.free(h);
        try m.hostnames.append(c.gpa, h);
    }

    /// The hostname an SSH machine reported.
    pub fn learnHostname(c: *Core, m: *Machine, name: []const u8) !void {
        const before = m.hostnames.items.len;
        if (name.len > 0) try c.addHostname(m, name);
        if (m.hostnames.items.len == before) return;
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var list: std.json.Array = .init(a);
        if (c.state.get("machineHostnames", m.id)) |old| if (old == .array) for (old.array.items) |h| {
            if (h == .string) try list.append(.{ .string = try a.dupe(u8, h.string) });
        };
        try list.append(.{ .string = m.hostnames.getLast() });
        try c.state.set("machineHostnames", m.id, .{ .array = list });
        try c.update();
    }

    /// Adds the SSH machines saved in herdr (`herdr machine list --json`) that
    /// aren't known yet, and returns how many. Each gets a stable local port,
    /// so its VS Code state, kept per origin, survives restarts.
    pub fn addSaved(c: *Core, listing: []const u8) !usize {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const list = json.parse(a, listing) catch return 0;
        if (list != .array) return 0;
        var added: usize = 0;
        next: for (list.array.items) |saved| {
            if (!json.boolean(saved, "enabled")) continue;
            const label = json.str(saved, "label") orelse continue;
            const target = json.str(saved, "target") orelse continue;
            // A target starting with "-" would be read as an ssh option.
            if (target.len == 0 or target[0] == '-') continue;
            const id = try text.machineId(a, label);
            for (c.machines.items) |m| if (mem.eql(u8, m.id, id)) continue :next;
            var port = if (c.state.get("machinePorts", id)) |p| (if (p == .integer) p.integer else 0) else 0;
            if (port == 0) {
                port = 47800;
                for (c.machines.items) |m| port = @max(port, m.port);
                if (json.get(c.state.data, "machinePorts")) |all| if (all == .object) for (all.object.values()) |p| {
                    if (p == .integer) port = @max(port, p.integer);
                };
                port += 1;
                try c.state.set("machinePorts", id, .{ .integer = port });
            }
            const def = try json.write(a, .{
                .id = id,
                .type = "ssh",
                .ssh = target,
                .hostnames = [_][]const u8{ label, text.sshHost(target) },
                .herdrSession = json.str(saved, "session"),
                .vscodePort = port,
            });
            _ = try c.addMachine(try json.parse(a, def));
            added += 1;
        }
        return added;
    }

    /// A new snapshot from a machine's herdr. Takes ownership of it.
    pub fn onSnapshot(c: *Core, m: *Machine, snapshot: std.json.Parsed(Value)) !void {
        const before = if (m.focused) |f| try c.gpa.dupe(u8, f) else null;
        defer if (before) |b| c.gpa.free(b);
        const first = m.snapshot == null;
        if (m.snapshot) |s| s.deinit();
        m.snapshot = snapshot;
        const id = json.str(snapshot.value, "focused_workspace_id");
        try m.setFocused(id);
        try c.update();
        try c.checkAgents(m);
        if (first or mem.eql(u8, before orelse "", id orelse "")) return;
        m.last_focus_at = c.now();
        try c.update();
    }

    /// herdr's own event that a workspace got focus.
    pub fn onWorkspaceFocused(c: *Core, m: *Machine, id: []const u8) !void {
        m.last_focus_at = c.now();
        if (m.snapshot != null) try m.setFocused(id);
        try c.update();
    }

    /// Acts on a new `spaceherd open` request in a pane, and clears its
    /// tokens, which tells the command it was taken.
    pub fn onPaneUpdated(c: *Core, m: *Machine, pane: ?Value) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const r = try text.openRequest(a, pane) orelse return;
        for (m.open_ids.items) |i| if (mem.eql(u8, i, r.id)) return;
        try m.open_ids.append(c.gpa, try c.gpa.dupe(u8, r.id));
        if (m.open_ids.items.len > 50) c.gpa.free(m.open_ids.orderedRemove(0));

        const pane_id = json.str(pane, "pane_id") orelse return;
        const workspace_id = json.str(pane, "workspace_id") orelse return;
        var tokens: std.json.ObjectMap = .empty;
        try tokens.put(a, "spaceherd_id", .null);
        for (0..r.tokens) |i| try tokens.put(a, try std.fmt.allocPrint(a, "spaceherd_{d}", .{i}), .null);
        try m.request("pane.report_metadata", .{ .pane_id = pane_id, .source = "spaceherd.open", .tokens = Value{ .object = tokens } });

        // The pane's space comes forward, and the file opens there.
        const key = try std.fmt.allocPrint(a, "{s}:{s}", .{ m.id, workspace_id });
        c.clearOpening();
        c.opening = .{
            .key = try c.gpa.dupe(u8, key),
            .kind = r.kind,
            .path = try c.gpa.dupe(u8, r.path),
            .cwd = if (paneFolder(pane)) |f| try c.gpa.dupe(u8, f) else null,
            .deadline = c.now() + switch_ms,
        };
        const space = try c.resolveSpace(a);
        if (space == .space and mem.eql(u8, space.space.key, key)) return c.finishOpening();
        try m.request("workspace.focus", .{ .workspace_id = workspace_id });
        c.timer.set(c.io);
    }

    fn clearOpening(c: *Core) void {
        const o = c.opening orelse return;
        c.gpa.free(o.key);
        c.gpa.free(o.path);
        if (o.cwd) |x| c.gpa.free(x);
        c.opening = null;
    }

    fn finishOpening(c: *Core) anyerror!void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const o = c.opening orelse return;
        const space = try c.resolveSpace(a);
        if (space != .space or !mem.eql(u8, space.space.key, o.key)) return;
        c.opening = null;
        defer {
            c.gpa.free(o.key);
            c.gpa.free(o.path);
            if (o.cwd) |x| c.gpa.free(x);
        }
        if (o.kind == 'd') {
            try c.pinFolder(o.key, o.path);
        } else if (try text.parseLink(a, o.path, o.cwd, space.space.machine.home)) |link| {
            if (link.file != null) try c.openFile(a, o.key, link);
        }
    }

    fn machineChanged(c: *Core, m: *Machine) !void {
        if (c.waiting != m) return;
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const target = try c.resolve(arena.allocator());
        if (target == .view) try c.showView(arena.allocator(), target.view.space, target.view.folder);
    }

    // Agents

    const agent_messages = std.StaticStringMap([]const u8).initComptime(.{ .{ "blocked", "needs your input" }, .{ "done", "finished" } });

    fn checkAgents(c: *Core, m: *Machine) !void {
        const snap = m.snapshot.?.value;
        const panes = json.items(snap, "panes");
        var buf: [512]u8 = undefined;
        for (panes) |pane| {
            const id = json.str(pane, "pane_id") orelse continue;
            const status = json.str(pane, "agent_status") orelse "";
            const known = m.statuses.getPtr(id);
            const changed = if (known) |k| !mem.eql(u8, k.*, status) else false;
            if (known == null) {
                try m.statuses.put(c.gpa, try c.gpa.dupe(u8, id), try c.gpa.dupe(u8, status));
            } else if (changed) {
                const new = try c.gpa.dupe(u8, status);
                c.gpa.free(known.?.*);
                known.?.* = new;
            }
            // Only on changes, so not on the first snapshot.
            const what = agent_messages.get(status) orelse continue;
            if (!changed) continue;
            const workspace_id = json.str(pane, "workspace_id") orelse "";
            const workspace = findBy(json.items(snap, "workspaces"), "workspace_id", workspace_id);
            const agent = findBy(json.items(snap, "agents"), "pane_id", id);
            const who = text.nonEmpty(json.str(agent, "name")) orelse text.nonEmpty(json.str(pane, "display_agent")) orelse
                text.nonEmpty(json.str(pane, "agent")) orelse "Agent";
            const title = std.fmt.bufPrint(&buf, "{s} {s}", .{ who, what }) catch what;
            const body = try std.fmt.allocPrint(c.gpa, "{s} · {s}", .{ json.str(workspace, "label") orelse workspace_id, m.id });
            defer c.gpa.free(body);
            try c.notify(status, title, body, .{ .machine = m.id, .workspace = workspace_id });
        }
        var i: usize = 0;
        while (i < m.statuses.count()) {
            const id = m.statuses.keys()[i];
            if (findBy(panes, "pane_id", id) != null) {
                i += 1;
                continue;
            }
            const status = m.statuses.values()[i];
            m.statuses.orderedRemoveAt(i);
            c.gpa.free(id);
            c.gpa.free(status);
        }
        var blocked: usize = 0;
        for (c.machines.items) |x| for (x.statuses.values()) |s| {
            if (mem.eql(u8, s, "blocked")) blocked += 1;
        };
        if (blocked == c.badge) return;
        c.badge = blocked;
        try c.emit(.{ .event = "badge", .count = blocked });
    }

    const Pane = struct { machine: []const u8, workspace: []const u8 };

    /// `kind` is "blocked", "done" or "herdr"; config.notifications says
    /// which are shown, and when.
    fn notify(c: *Core, kind: []const u8, title: []const u8, body: []const u8, target: ?Pane) !void {
        const settings = json.get(c.config, "notifications");
        for (json.items(settings, "events")) |e| {
            if (e == .string and mem.eql(u8, e.string, kind)) break;
        } else return;
        if (json.boolean(settings, "bounce")) try c.emit(.{ .event = "bounce" });
        const when = json.str(settings, "system") orelse "";
        if (!mem.eql(u8, when, "always") and !(mem.eql(u8, when, "unfocused") and !c.focused)) return;
        try c.emit(.{
            .event = "notify",
            .title = title,
            .body = body,
            .machine = if (target) |t| t.machine else null,
            .workspace = if (target) |t| t.workspace else null,
        });
    }

    pub fn onOsc(c: *Core, code: u32, payload: []const u8) !void {
        const alert = text.parseOsc(code, payload) orelse return;
        try c.notify("herdr", alert.title, alert.body, null);
    }

    pub fn onBell(c: *Core) !void {
        if (json.boolean(json.get(c.config, "notifications"), "bounce")) try c.emit(.{ .event = "bounce" });
    }

    /// A notification was clicked: switch to its space.
    pub fn activate(c: *Core, machine: []const u8, workspace: []const u8) !void {
        for (c.machines.items) |m| {
            if (mem.eql(u8, m.id, machine)) try m.request("workspace.focus", .{ .workspace_id = workspace });
        }
    }

    // Spaces

    /// herdr's window title, "{hostname}: {workspace}".
    pub fn onTitle(c: *Core, title: []const u8) !void {
        const new = if (text.parseTitle(title)) |t| try c.gpa.dupe(u8, t.host) else null;
        if (c.host) |h| c.gpa.free(h);
        c.host = new;
        try c.update();
    }

    /// The machine the title names. Without a title, the one whose focus
    /// changed last. A host no machine knows yet gives none: guessing would
    /// show another space.
    fn activeMachine(c: *const Core) ?*Machine {
        if (c.host) |h| {
            for (c.machines.items) |m| if (text.matchesHost(m.hostnames.items, h)) return m;
            return null;
        }
        var best: ?*Machine = null;
        for (c.machines.items) |m| if (best == null or m.last_focus_at > best.?.last_focus_at) {
            best = m;
        };
        return best;
    }

    /// The focused space. The title's label is ignored for now because of
    /// https://github.com/herdrdev/herdr/issues/3200; see src/main/spaces.js.
    fn resolveSpace(c: *const Core, a: Allocator) !Resolved {
        const m = c.activeMachine() orelse return .{ .message = "Waiting for herdr…" };
        const snap = if (m.snapshot) |s| s.value else return .{ .message = "Waiting for herdr…" };
        const id = m.focused orelse return .{ .message = "No workspace focused." };
        const w = findBy(json.items(snap, "workspaces"), "workspace_id", id) orelse return .{ .message = "No workspace focused." };
        return .{ .space = .{
            .machine = m,
            .snapshot = snap,
            .workspace = w,
            .id = id,
            .label = json.str(w, "label") orelse "",
            .key = try std.fmt.allocPrint(a, "{s}:{s}", .{ m.id, id }),
        } };
    }

    fn isOpen(c: *const Core, key: []const u8) bool {
        const v = c.state.get("vscodeOpen", key) orelse return false;
        return v == .bool and v.bool;
    }

    const Target = union(enum) {
        closed: ?Space,
        no_folder: Space,
        view: struct { space: Space, folder: []const u8 },
    };

    fn resolve(c: *Core, a: Allocator) !Target {
        const r = try c.resolveSpace(a);
        if (r == .message) return .{ .closed = null };
        const s = r.space;
        if (!c.isOpen(s.key)) return .{ .closed = s };
        const by_label = try std.fmt.allocPrint(a, "{s}:{s}", .{ s.machine.id, s.label });
        if (text.nonEmpty(json.str(json.get(c.config, "folderOverrides"), by_label))) |f| return .{ .view = .{ .space = s, .folder = f } };
        if (c.state.get("pinnedFolders", s.key)) |p| if (p == .string and p.string.len > 0) {
            return .{ .view = .{ .space = s, .folder = try a.dupe(u8, p.string) } };
        };
        const folder = text.workspaceFolder(s.snapshot, s.id) orelse return .{ .no_folder = s };
        try c.state.set("pinnedFolders", s.key, .{ .string = folder });
        return .{ .view = .{ .space = s, .folder = folder } };
    }

    /// Works out what to show and emits events for what changed.
    pub fn update(c: *Core) anyerror!void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const target = try c.resolve(a);
        const id = switch (target) {
            .closed => |s| try std.fmt.allocPrint(a, "closed|{s}", .{if (s) |x| x.key else ""}),
            .no_folder => |s| try std.fmt.allocPrint(a, "no folder|{s}|{s}", .{ s.key, s.label }),
            .view => |v| try std.fmt.allocPrint(a, "{s}|{s}", .{ v.space.key, v.folder }),
        };
        if (!c.settled) {
            // A space without a folder doesn't settle, as in the Electron app.
            const rests = switch (target) {
                .closed => |s| s != null,
                .no_folder => false,
                .view => true,
            };
            if (!rests) {
                try replace(c.gpa, &c.settling, null);
                c.settle_at = null;
            } else if (c.settling == null or !mem.eql(u8, c.settling.?, id)) {
                try replace(c.gpa, &c.settling, id);
                c.settle_at = c.now() + settle_ms;
                c.timer.set(c.io);
            }
            return;
        }
        if (c.current == null or !mem.eql(u8, c.current.?, id)) {
            try replace(c.gpa, &c.current, id);
            c.waiting = null;
            try c.emit(.{ .event = "layout", .open = target != .closed });
            switch (target) {
                .closed => |s| {
                    try c.emit(.{ .event = "hide" });
                    try c.emitTitle(a, s);
                },
                .no_folder => |s| {
                    try c.emitMessage(try std.fmt.allocPrint(a, "No folder known for “{s}”.", .{s.label}), null, null);
                    try c.emitTitle(a, null);
                },
                .view => |v| {
                    try c.emitTitle(a, v.space);
                    try c.showView(a, v.space, v.folder);
                },
            }
        }
        if (c.opening != null) try c.finishOpening();
    }

    fn replace(gpa: Allocator, dest: *?[]u8, new: ?[]const u8) !void {
        const copy = if (new) |n| try gpa.dupe(u8, n) else null;
        if (dest.*) |old| gpa.free(old);
        dest.* = copy;
    }

    fn emitTitle(c: *Core, a: Allocator, s: ?Space) !void {
        const title = if (s) |x| try std.fmt.allocPrint(a, "{s} — {s}", .{ x.label, x.machine.id }) else "spaceherd";
        try c.emit(.{ .event = "title", .title = title });
    }

    const Button = struct { label: []const u8, link: []const u8 };

    fn emitMessage(c: *Core, message: []const u8, detail: ?[]const u8, button: ?Button) !void {
        try c.emit(.{ .event = "message", .text = message, .detail = detail, .button = button });
    }

    /// Shows the space's view, or how far starting its server is.
    fn showView(c: *Core, a: Allocator, s: Space, folder: []const u8) !void {
        const m = s.machine;
        const live = c.live.contains(s.key);
        if (live or (m.vscode == .ready and m.token != null)) {
            c.waiting = null;
            if (!live) try c.live.put(c.gpa, try c.gpa.dupe(u8, s.key), {});
            return c.emit(.{
                .event = "show",
                .key = s.key,
                .machine = m.id,
                .url = try text.vscodeUrl(a, m.port, folder, m.token orelse ""),
            });
        }
        // Later changes of the machine come back here (machineChanged).
        c.waiting = m;
        const f = m.failure orelse
            return c.emitMessage(try std.fmt.allocPrint(a, "Starting VS Code for {s}…", .{folder}), text.nonEmpty(m.status), null);
        const n = f.no_code orelse
            return c.emitMessage(try std.fmt.allocPrint(a, "VS Code couldn't start for {s}", .{folder}), f.message, null);
        try c.emitMessage(f.message, try std.fmt.allocPrint(a, "spaceherd can download Microsoft's standalone VS Code CLI (a single `code` command, a 13 MB download) " ++
            "into ~/.config/spaceherd/bin on {s}. It's only used by spaceherd.\n\n" ++
            "Or install VS Code on {s} yourself and restart spaceherd:\n{s}", .{ n.host, n.host, n.hint }), .{
            .label = try std.fmt.allocPrint(a, "Download VS Code's CLI on {s}", .{n.host}),
            .link = download_link,
        });
    }

    /// A space's view went from one URL to another. When that's another folder,
    /// opened in VS Code itself, the space keeps it. Not when the view was at
    /// an older folder than the space's, or one from folderOverrides.
    pub fn viewMoved(c: *Core, key: []const u8, from: []const u8, to: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const old = try text.urlFolder(a, from) orelse return;
        const new = try text.urlFolder(a, to) orelse return;
        if (mem.eql(u8, old, new)) return;
        const pinned = c.state.get("pinnedFolders", key) orelse return;
        if (pinned != .string or !mem.eql(u8, pinned.string, old)) return;
        const m = for (c.machines.items) |m| {
            if (key.len > m.id.len and key[m.id.len] == ':' and mem.startsWith(u8, key, m.id)) break m;
        } else return;
        // The view is there already, so nothing is to be shown again.
        const shown = if (c.current) |id| mem.eql(u8, id, try std.fmt.allocPrint(a, "{s}|{s}", .{ key, old })) else false;
        try c.state.set("pinnedFolders", key, .{ .string = new });
        if (shown) try replace(c.gpa, &c.current, try std.fmt.allocPrint(a, "{s}|{s}", .{ key, new }));
        try c.emit(.{ .event = "view_url", .key = key, .url = try text.vscodeUrl(a, m.port, new, m.token orelse "") });
    }

    /// The app closed a space's view, e.g. because it was idle.
    pub fn viewClosed(c: *Core, key: []const u8) void {
        const kv = c.live.fetchOrderedRemove(key) orelse return;
        c.gpa.free(kv.key);
    }

    fn setOpen(c: *Core, key: []const u8, open: bool) !void {
        try c.state.set("vscodeOpen", key, if (open) .{ .bool = true } else null);
    }

    fn refresh(c: *Core) !void {
        try replace(c.gpa, &c.current, null);
        try c.update();
    }

    /// The button on a message page.
    pub fn onMessageLink(c: *Core, link: []const u8) !void {
        const m = c.waiting orelse return;
        if (!mem.eql(u8, link, download_link) or m.failure == null or m.failure.?.no_code == null) return;
        m.resetVSCode();
        try m.setStatus("Downloading VS Code's CLI…", .{});
        m.download.set(c.io);
    }

    /// Pins the current space to the focused pane's directory, and opens VS Code.
    pub fn repinToFocusedPane(c: *Core) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const r = try c.resolveSpace(arena.allocator());
        if (r != .space) return;
        const s = r.space;
        // Right after a switch the focused pane can still be the last space's.
        const pane = if (s.machine.focusedPane()) |p| (if (mem.eql(u8, json.str(p, "workspace_id") orelse "", s.id)) p else null) else null;
        const folder = (if (pane != null) paneFolder(pane) else text.workspaceFolder(s.snapshot, s.id)) orelse return;
        try c.pinFolder(s.key, folder);
    }

    /// `code DIR` in a pane of the space: VS Code on, at DIR.
    fn pinFolder(c: *Core, key: []const u8, folder: []const u8) !void {
        try c.state.set("pinnedFolders", key, .{ .string = folder });
        try c.setOpen(key, true);
        try c.refresh();
    }

    /// Opening pins the folder the focused pane is in now. Closing closes the
    /// view, which ends its extension host on the server.
    pub fn toggleVSCode(c: *Core) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const r = try c.resolveSpace(arena.allocator());
        if (r != .space) return;
        if (!c.isOpen(r.space.key)) return c.repinToFocusedPane();
        try c.setOpen(r.space.key, false);
        try c.refresh();
        c.viewClosed(r.space.key);
        try c.emit(.{ .event = "close", .key = r.space.key });
    }

    fn openFile(c: *Core, a: Allocator, key: []const u8, link: text.Link) !void {
        if (!c.isOpen(key)) try c.toggleVSCode();
        try c.emit(.{ .event = "open_file", .key = key, .target = try link.target(a) });
    }

    /// Text clicked in herdr with Cmd or Ctrl held.
    pub fn openLink(c: *Core, clicked: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const r = try c.resolveSpace(a);
        if (r != .space) return;
        const m = r.space.machine;
        const link = try text.parseLink(a, clicked, paneFolder(m.focusedPane()), m.home) orelse return;
        if (link.url) |url| return c.emit(.{ .event = "open_url", .url = url });
        try c.openFile(a, r.space.key, link);
    }

    /// What to paste for files dropped on herdr, one paste each. Files from VS
    /// Code are on the machine herdr is showing; files from outside are on this
    /// one. For an SSH machine herdr copies an image there and pastes its path
    /// on that machine, but only when a paste is one path and nothing else.
    pub fn drop(c: *Core, a: Allocator, resources: []const u8, fallback: []const u8, files: []const []const u8) ![]const []const u8 {
        const m = c.activeMachine();
        var pastes: std.ArrayList([]const u8) = .empty;
        if (files.len > 0 and m != null and m.?.ssh) {
            for (files) |f| try pastes.appendSlice(a, &.{ try text.escapePath(a, f), " " });
            return pastes.items;
        }
        const cwd = if (m) |x| paneFolder(x.focusedPane()) else null;
        const all = try text.dropText(a, resources, fallback, files, cwd, if (m) |x| x.home else null);
        if (all.len > 0) try pastes.append(a, all);
        return pastes.items;
    }

    // Time

    /// When `tick` is due next, in the same time as `now`.
    pub fn deadline(c: *const Core) ?i64 {
        const o = if (c.opening) |o| o.deadline else return c.settle_at;
        return @min(o, c.settle_at orelse return o);
    }

    pub fn tick(c: *Core) !void {
        const t = c.now();
        if (c.settle_at) |at| if (t >= at) {
            c.settle_at = null;
            c.settled = true;
            try c.update();
        };
        if (c.opening) |o| if (t >= o.deadline) c.clearOpening();
    }
};
