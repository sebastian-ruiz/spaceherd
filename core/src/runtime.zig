//! The part of the core that talks to the world: herdr's sockets, SSH, and VS
//! Code's servers. Each machine has a few tasks that wait on those and pass
//! what they learn to core.zig, under its lock. When that leaves events for
//! the app, `wakeup` is called (on any thread) and the app collects them.
const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const Value = json.Value;
const text = @import("text.zig");
const config = @import("config.zig");
const scripts = @import("scripts.zig");
const herdr = @import("herdr.zig");
const core_mod = @import("core.zig");
const Core = core_mod.Core;
const Machine = core_mod.Machine;
const Updates = @import("updates.zig").Updates;

const poll_ms = 1500;
const sync_ms = 15000;
const server_wait_ms = 300000;
const ssh_port_offset = 1000;
const platform: text.Platform = if (@import("builtin").os.tag == .macos) .mac else .linux;

pub const Runtime = struct {
    gpa: Allocator,
    threaded: Io.Threaded,
    io: Io,
    arena: std.heap.ArenaAllocator,
    core: Core,
    /// The environment for herdr, ssh and code.
    env: std.process.Environ.Map,
    home: []const u8,
    /// ~/.config/spaceherd: a machine's VS Code server is shared by every
    /// spaceherd that uses the machine, so its token has a fixed place.
    shared_dir: []const u8,
    links: std.ArrayList(*Link) = .empty,
    tasks: Io.Group = .init,
    updates: ?*Updates = null,
    wakeup: *const fn (?*anyopaque) callconv(.c) void,
    userdata: ?*anyopaque,

    pub fn create(gpa: Allocator, environ: std.process.Environ, wakeup: *const fn (?*anyopaque) callconv(.c) void, userdata: ?*anyopaque) !*Runtime {
        const r = try gpa.create(Runtime);
        errdefer gpa.destroy(r);
        r.threaded = .init(gpa, .{ .environ = environ });
        errdefer r.threaded.deinit();
        r.io = r.threaded.io();
        r.arena = .init(gpa);
        errdefer r.arena.deinit();
        const a = r.arena.allocator();
        r.gpa = gpa;
        r.links = .empty;
        r.tasks = .init;
        r.updates = null;
        r.wakeup = wakeup;
        r.userdata = userdata;
        r.env = try environ.createMap(a);
        r.home = r.env.get("HOME") orelse return error.NoHome;
        r.shared_dir = try std.fs.path.join(a, &.{ r.home, ".config", "spaceherd" });
        try r.setUpEnv(a);

        const dir = text.nonEmpty(r.env.get("SPACEHERD_DIR")) orelse r.shared_dir;
        const cwd: Io.Dir = .cwd();
        _ = try cwd.createDirPathStatus(r.io, dir, .fromMode(0o700));
        const config_path = try std.fs.path.join(a, &.{ dir, "config.json" });
        const user = cwd.readFileAlloc(r.io, config_path, a, .limited(16 << 20)) catch |err| switch (err) {
            error.FileNotFound => blk: {
                try cwd.writeFile(r.io, .{ .sub_path = config_path, .data = "{}\n" });
                break :blk null;
            },
            else => return err,
        };
        var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
        r.core = .{
            .gpa = gpa,
            .io = r.io,
            .config = try config.merge(a, user, try std.posix.gethostname(&host_buf), platform),
            .state = try .load(gpa, r.io, try std.fs.path.join(a, &.{ dir, "state.json" })),
            .ssh_port_offset = ssh_port_offset,
        };
        errdefer r.core.deinit();
        for (json.items(r.core.config, "machines")) |def| _ = try r.core.addMachine(def);
        return r;
    }

    pub fn destroy(r: *Runtime) void {
        // The sync task adds links, so it ends before they do.
        r.tasks.cancel(r.io);
        if (r.updates) |u| u.deinit();
        for (r.links.items) |l| {
            l.tasks.cancel(r.io);
            l.arena.deinit();
            r.gpa.destroy(l);
        }
        r.links.deinit(r.gpa);
        r.core.deinit();
        r.arena.deinit();
        r.threaded.deinit();
        r.gpa.destroy(r);
    }

    /// Apps started from Finder or a desktop get a minimal PATH and maybe no
    /// locale: take PATH from a login shell, and use UTF-8 (without it, what
    /// herdr copies through pbcopy is read as Mac Roman).
    fn setUpEnv(r: *Runtime, a: Allocator) !void {
        const shell = text.nonEmpty(r.env.get("SHELL")) orelse if (platform == .mac) "/bin/zsh" else "/bin/sh";
        if (std.process.run(a, r.io, .{
            .argv = &.{ shell, "-ilc", "printf \"__CM__%s__CM__\" \"$PATH\"" },
            .environ_map = &r.env,
            .timeout = herdr.after(r.io, 5000),
        })) |result| {
            if (mem.indexOf(u8, result.stdout, "__CM__")) |i| {
                const rest = result.stdout[i + 6 ..];
                if (mem.lastIndexOf(u8, rest, "__CM__")) |end| try r.env.put("PATH", rest[0..end]);
            }
        } else |err| std.log.warn("could not read PATH from the login shell: {t}", .{err});
        const locale = for ([_][]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |k| {
            if (text.nonEmpty(r.env.get(k))) |v| break v;
        } else "";
        if (std.ascii.findIgnoreCase(locale, "utf-8") == null and std.ascii.findIgnoreCase(locale, "utf8") == null) {
            _ = r.env.orderedRemove("LC_ALL");
            try r.env.put("LANG", "en_US.UTF-8");
            try r.env.put("LC_CTYPE", "en_US.UTF-8");
        }
    }

    pub fn start(r: *Runtime) !void {
        try r.startLinks();
        try r.tasks.concurrent(r.io, timerTask, .{r});
        try r.tasks.concurrent(r.io, syncTask, .{r});
    }

    pub fn lock(r: *Runtime) void {
        r.core.lock.lockUncancelable(r.io);
    }

    /// Releases the core, and tells the app if there is something for it.
    pub fn unlock(r: *Runtime) void {
        const pending = r.core.events.items.len > 0;
        r.core.lock.unlock(r.io);
        if (pending) r.wakeup(r.userdata);
    }

    /// Starts the tasks of machines that have none yet.
    fn startLinks(r: *Runtime) !void {
        while (true) {
            r.lock();
            const m = if (r.links.items.len < r.core.machines.items.len) r.core.machines.items[r.links.items.len] else null;
            r.unlock();
            const l = try r.gpa.create(Link);
            l.* = .{ .r = r, .m = m orelse return r.gpa.destroy(l), .arena = .init(r.gpa) };
            r.links.append(r.gpa, l) catch |err| {
                r.gpa.destroy(l);
                return err;
            };
            try l.start();
        }
    }

    fn timerTask(r: *Runtime) Io.Cancelable!void {
        while (true) {
            r.core.timer.reset();
            r.lock();
            r.core.tick() catch |err| std.log.err("tick: {t}", .{err});
            const due = r.core.deadline();
            const now = r.core.now();
            r.unlock();
            const timeout: Io.Timeout = if (due) |d| herdr.after(r.io, @max(d - now, 1)) else .none;
            r.core.timer.waitTimeout(r.io, timeout) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => return error.Canceled,
            };
        }
    }

    /// Picks up machines added with `herdr machine add` while running.
    fn syncTask(r: *Runtime) Io.Cancelable!void {
        while (true) {
            if (r.run(&.{ "herdr", "machine", "list", "--json" }, null)) |result| {
                defer result.free(r.gpa);
                if (result.ok) {
                    r.lock();
                    const added = r.core.addSaved(result.out) catch 0;
                    r.unlock();
                    if (added > 0) r.startLinks() catch |err| std.log.err("starting machines: {t}", .{err});
                }
            } else |err| if (err == error.Canceled) return error.Canceled;
            try r.io.sleep(.fromMilliseconds(sync_ms), .awake);
        }
    }

    // Programs

    /// The file `name` runs, looked up in our PATH: std.process.spawn would
    /// use the app's own.
    fn find(r: *Runtime, a: Allocator, name: []const u8) ![]const u8 {
        if (mem.indexOfScalar(u8, name, '/') != null) return name;
        var it = mem.tokenizeScalar(u8, r.env.get("PATH") orelse "", ':');
        while (it.next()) |dir| {
            const p = try std.fs.path.join(a, &.{ dir, name });
            Io.Dir.cwd().access(r.io, p, .{ .execute = true }) catch continue;
            const stat = Io.Dir.cwd().statFile(r.io, p, .{}) catch continue;
            if (stat.kind == .file) return p;
        }
        return error.FileNotFound;
    }

    pub const Output = struct {
        ok: bool,
        code: u32,
        out: []u8,
        err: []u8,
        pub fn free(o: Output, gpa: Allocator) void {
            gpa.free(o.out);
            gpa.free(o.err);
        }
    };

    /// Runs a program to its end, with `stdin` as its input.
    pub fn run(r: *Runtime, argv: []const []const u8, stdin: ?[]const u8) !Output {
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const args = try arena.allocator().dupe([]const u8, argv);
        args[0] = try r.find(arena.allocator(), argv[0]);
        var child = try std.process.spawn(r.io, .{
            .argv = args,
            .environ_map = &r.env,
            .stdin = if (stdin != null) .pipe else .ignore,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        defer child.kill(r.io);
        // Scripts are smaller than a pipe holds, so this can't block on output.
        if (stdin) |s| {
            child.stdin.?.writeStreamingAll(r.io, s) catch |err| if (err == error.Canceled) return error.Canceled;
            child.stdin.?.close(r.io);
            child.stdin = null;
        }
        var err_text: []u8 = &.{};
        errdefer r.gpa.free(err_text);
        var err_task = try r.io.concurrent(readAll, .{ r.gpa, r.io, child.stderr.? });
        const out = readAll(r.gpa, r.io, child.stdout.?) catch |err| {
            if (err_task.cancel(r.io)) |e| r.gpa.free(e) else |_| {}
            return err;
        };
        errdefer r.gpa.free(out);
        err_text = try err_task.await(r.io);
        const term = try child.wait(r.io);
        return .{ .ok = term.success(), .code = if (term == .exited) term.exited else 255, .out = out, .err = err_text };
    }

    fn readAll(gpa: Allocator, io: Io, file: Io.File) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = file.readStreaming(io, &.{&buf}) catch |err| switch (err) {
                error.EndOfStream => break,
                else => return err,
            };
            try out.appendSlice(gpa, buf[0..n]);
        }
        return out.toOwnedSlice(gpa);
    }

    /// The bytes that start a search in herdr. Its config is the local one:
    /// the terminal runs a local herdr client.
    pub fn findSequence(r: *Runtime, a: Allocator) !?[]const u8 {
        const base = text.nonEmpty(r.env.get("XDG_CONFIG_HOME")) orelse try std.fs.path.join(a, &.{ r.home, ".config" });
        const path = try std.fs.path.join(a, &.{ base, "herdr", "config.toml" });
        return text.findSequence(a, Io.Dir.cwd().readFileAlloc(r.io, path, a, .limited(1 << 20)) catch "");
    }

    /// Adds or removes the `code` function in the shell files on every machine.
    /// The result comes as a "code_command" event.
    pub fn codeCommand(r: *Runtime, install: bool) !void {
        try r.tasks.concurrent(r.io, codeCommandTask, .{ r, install });
    }

    fn codeCommandTask(r: *Runtime, install: bool) Io.Cancelable!void {
        r.codeCommandAll(install) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            std.log.err("code command: {t}", .{err});
        };
    }

    fn codeCommandAll(r: *Runtime, install: bool) !void {
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        r.lock();
        const machines = a.dupe(*Machine, r.core.machines.items);
        r.unlock();
        const list = try machines;
        const results = try a.alloc([]const u8, list.len);
        @memset(results, "");
        var group: Io.Group = .init;
        defer group.cancel(r.io);
        for (list, results) |m, *out| try group.concurrent(r.io, codeCommandOne, .{ r, m, install, out });
        try group.await(r.io);
        defer for (results) |x| r.gpa.free(x);
        const joined = try mem.join(a, "\n", results);
        r.lock();
        defer r.unlock();
        const e = try json.write(r.gpa, .{ .event = "code_command", .installed = install, .result = joined });
        r.core.events.append(r.gpa, e) catch |err| {
            r.gpa.free(e);
            return err;
        };
    }

    fn codeCommandOne(r: *Runtime, m: *Machine, install: bool, out: *[]const u8) Io.Cancelable!void {
        out.* = r.codeCommandOn(m, install) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => std.fmt.allocPrint(r.gpa, "{s}: failed ({t})", .{ m.id, err }) catch "",
        };
    }

    fn codeCommandOn(r: *Runtime, m: *Machine, install: bool) ![]const u8 {
        const result = try r.runScript(m, scripts.code_command, if (install) "install" else "uninstall");
        defer result.free(r.gpa);
        if (!result.ok) return std.fmt.allocPrint(r.gpa, "{s}: failed ({s})", .{ m.id, firstLine(result.err) });
        var w: Io.Writer.Allocating = .init(r.gpa);
        errdefer w.deinit();
        var it = mem.tokenizeScalar(u8, result.out, '\n');
        while (it.next()) |line| try w.writer.print("{s}{s}: {s}", .{ if (w.written().len > 0) "\n" else "", m.id, line });
        if (w.written().len == 0) try w.writer.print("{s}: nothing to change", .{m.id});
        return w.toOwnedSlice();
    }

    /// Runs a shell script on the machine; `arg` is a plain word or empty.
    fn runScript(r: *Runtime, m: *Machine, script: []const u8, arg: []const u8) !Output {
        if (!m.ssh) return r.run(if (arg.len > 0) &.{ "/bin/sh", "-s", arg } else &.{ "/bin/sh", "-s" }, script);
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const command = try mem.concat(a, u8, &.{ "sh -s ", arg });
        return r.run(try sshArgs(a, m, &.{ "-o", "ConnectTimeout=10" }, mem.trimEnd(u8, command, " ")), script);
    }
};

fn firstLine(s: []const u8) []const u8 {
    const t = mem.trim(u8, s, " \r\n\t");
    return t[0 .. mem.indexOfScalar(u8, t, '\n') orelse t.len];
}

fn sshArgs(a: Allocator, m: *Machine, extra: []const []const u8, command: []const u8) ![]const []const u8 {
    return mem.concat(a, []const u8, &.{
        &.{
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "ServerAliveInterval=15",
            "-o",
            "ServerAliveCountMax=3",
            "-o",
            "ExitOnForwardFailure=yes",
            "-o",
            "StreamLocalBindUnlink=yes",
        },
        extra,
        &.{ json.str(m.def, "ssh") orelse return error.NoSshTarget, command },
    });
}

/// Waits until VS Code's server answers with our token. 403 means another
/// server has the port, with another token; waiting won't change that.
fn waitForServer(io: Io, port: i64, token: []const u8, wait_ms: i64) !void {
    const start = Io.Clock.awake.now(io).toMilliseconds();
    while (true) {
        if (serverStatus(io, port, token)) |status| {
            return if (status == 403) error.OtherServer else {};
        } else |err| if (err == error.Canceled) return error.Canceled;
        if (Io.Clock.awake.now(io).toMilliseconds() - start > wait_ms) return error.NoServer;
        try io.sleep(.fromMilliseconds(500), .awake);
    }
}

fn serverStatus(io: Io, port: i64, token: []const u8) !u16 {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(std.math.cast(u16, port) orelse return error.BadPort) };
    const stream = try address.connect(io, .{ .mode = .stream });
    defer stream.close(io);
    var buf: [512]u8 = undefined;
    try herdr.writeAll(io, stream, try std.fmt.bufPrint(&buf, "GET /?tkn={s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nConnection: close\r\n\r\n", .{ token, port }));
    const timeout = herdr.after(io, 2000);
    var have: usize = 0;
    while (have < 12) {
        const n = try herdr.readSome(io, stream, buf[have..], timeout);
        if (n == 0) return error.Closed;
        have += n;
    }
    if (!mem.startsWith(u8, &buf, "HTTP/1.")) return error.NotHttp;
    return std.fmt.parseInt(u16, buf[9..12], 10);
}

/// The tasks that keep one machine connected.
const Link = struct {
    r: *Runtime,
    m: *Machine,
    arena: std.heap.ArenaAllocator,
    tasks: Io.Group = .init,
    /// herdr's socket on this computer: its own, or the one ssh forwards.
    socket: []const u8 = "",
    retry_ms: i64 = 1000,

    fn start(l: *Link) !void {
        const r = l.r;
        const a = l.arena.allocator();
        if (l.m.ssh) {
            // Paths of unix sockets are limited to about 100 bytes, so it's
            // short. Not the Electron app's folder: ssh would take its sockets.
            const dir = try std.fmt.allocPrint(a, "{s}/spaceherd2-{d}", .{ text.nonEmpty(r.env.get("SPACEHERD_SOCKET_DIR")) orelse "/tmp", std.c.getuid() });
            _ = try Io.Dir.cwd().createDirPathStatus(r.io, dir, .fromMode(0o700));
            l.socket = try std.fmt.allocPrint(a, "{s}/{s}-herdr.sock", .{ dir, l.m.id });
            try l.tasks.concurrent(r.io, sshTask, .{l});
            try l.tasks.concurrent(r.io, downloadTask, .{l});
            return;
        }
        r.lock();
        const home = l.m.setHome(r.home);
        r.unlock();
        try home;
        l.socket = json.str(l.m.def, "herdrSocket") orelse blk: {
            const base = text.nonEmpty(r.env.get("XDG_CONFIG_HOME")) orelse try std.fs.path.join(a, &.{ r.home, ".config" });
            break :blk try std.fs.path.join(a, &.{ base, "herdr", "herdr.sock" });
        };
        try l.connectHerdr();
        try l.tasks.concurrent(r.io, localTask, .{l});
    }

    fn connectHerdr(l: *Link) !void {
        try l.tasks.concurrent(l.r.io, pollTask, .{l});
        try l.tasks.concurrent(l.r.io, eventsTask, .{l});
    }

    // herdr

    /// Sends waiting requests and keeps the snapshot fresh. herdr pushes no
    /// event when an agent's status changes, so it's also asked regularly.
    fn pollTask(l: *Link) Io.Cancelable!void {
        const r = l.r;
        while (true) {
            l.m.wake.reset();
            while (true) {
                r.lock();
                const next = if (l.m.requests.items.len > 0) l.m.requests.orderedRemove(0) else null;
                r.unlock();
                const q = next orelse break;
                defer r.gpa.free(q.params);
                herdr.request(r.gpa, r.io, l.socket, q.method, q.params) catch |err| {
                    if (err == error.Canceled) return error.Canceled;
                    std.log.warn("[{s}] {s}: {t}", .{ l.m.id, q.method, err });
                };
            }
            // Not reachable (starting, or ssh reconnecting): keep the last one.
            if (herdr.snapshot(r.gpa, r.io, l.socket)) |snapshot| {
                r.lock();
                defer r.unlock();
                r.core.onSnapshot(l.m, snapshot) catch |err| std.log.err("[{s}] snapshot: {t}", .{ l.m.id, err });
            } else |err| if (err == error.Canceled) return error.Canceled;
            l.m.wake.waitTimeout(r.io, herdr.after(r.io, poll_ms)) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => return error.Canceled,
            };
        }
    }

    const Handler = struct {
        l: *Link,
        retry_ms: *i64,

        pub fn onMessage(h: Handler, name: ?[]const u8, data: ?Value) !void {
            const r = h.l.r;
            h.retry_ms.* = 500;
            if (name) |n| {
                r.lock();
                defer r.unlock();
                if (mem.eql(u8, n, "pane_updated")) return r.core.onPaneUpdated(h.l.m, json.get(data, "pane"));
                if (mem.eql(u8, n, "workspace_focused")) {
                    if (json.str(data, "workspace_id")) |id| try r.core.onWorkspaceFocused(h.l.m, id);
                }
            }
            // Something changed, or we just (re)connected.
            h.l.m.wake.set(r.io);
        }
    };

    fn eventsTask(l: *Link) Io.Cancelable!void {
        var retry_ms: i64 = 500;
        while (true) {
            herdr.listen(l.r.gpa, l.r.io, l.socket, Handler{ .l = l, .retry_ms = &retry_ms }) catch |err| {
                if (err == error.Canceled) return error.Canceled;
            };
            try l.r.io.sleep(.fromMilliseconds(retry_ms), .awake);
            retry_ms = @min(retry_ms * 2, 10000);
        }
    }

    // VS Code

    fn status(l: *Link, comptime fmt: []const u8, args: anytype) void {
        l.r.lock();
        defer l.r.unlock();
        l.m.setStatus(fmt, args) catch |err| std.log.err("[{s}] status: {t}", .{ l.m.id, err });
    }

    fn fail(l: *Link, no_code: ?Machine.NoCode, comptime fmt: []const u8, args: anytype) void {
        const message = std.fmt.allocPrint(l.r.gpa, fmt, args) catch return;
        defer l.r.gpa.free(message);
        std.log.warn("[{s}] {s}", .{ l.m.id, message });
        l.r.lock();
        defer l.r.unlock();
        l.m.vscodeFailed(message, no_code) catch |err| std.log.err("[{s}] {t}", .{ l.m.id, err });
    }

    fn ready(l: *Link) void {
        l.r.lock();
        defer l.r.unlock();
        l.m.vscodeReady() catch |err| std.log.err("[{s}] {t}", .{ l.m.id, err });
    }

    /// Waits for the server and reports how it went.
    fn await(l: *Link, token: []const u8) Io.Cancelable!void {
        if (waitForServer(l.r.io, l.m.port, token, server_wait_ms)) |_| l.ready() else |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.OtherServer => l.fail(null, "Port {d} is held by a VS Code server with a different token", .{l.m.port}),
            else => l.fail(null, "serve-web on port {d} did not start", .{l.m.port}),
        }
    }

    fn codeName(l: *Link) []const u8 {
        return json.str(l.m.def, "codeCommand") orelse "code";
    }

    fn localTask(l: *Link) Io.Cancelable!void {
        l.startLocal() catch |err| {
            if (err == error.Canceled) return error.Canceled;
            l.fail(null, "Couldn't start VS Code's server: {t}", .{err});
        };
    }

    fn startLocal(l: *Link) !void {
        const r = l.r;
        const a = l.arena.allocator();
        const cwd: Io.Dir = .cwd();
        const bin = try std.fs.path.join(a, &.{ r.shared_dir, "bin" });
        _ = try cwd.createDirPathStatus(r.io, r.shared_dir, .fromMode(0o700));
        _ = try cwd.createDirPathStatus(r.io, bin, .fromMode(0o755));
        installFile(r, a, try std.fs.path.join(a, &.{ bin, "spaceherd" }), scripts.cli, 0o755) catch |err|
            std.log.warn("installing the spaceherd command: {t}", .{err});
        const data_dir = json.str(l.m.def, "vscodeServerDataDir") orelse text.nonEmpty(r.env.get("VSCODE_AGENT_FOLDER")) orelse
            try std.fs.path.join(a, &.{ r.home, ".vscode-server" });
        @import("extension.zig").install(a, r.io, data_dir) catch |err|
            std.log.warn("installing the VS Code extension: {t}", .{err});

        const token_file = try std.fs.path.join(a, &.{ r.shared_dir, "vscode-token" });
        var token: []const u8 = mem.trim(u8, cwd.readFileAlloc(r.io, token_file, a, .limited(4096)) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        }, " \r\n\t");
        if (token.len == 0) {
            var bytes: [24]u8 = undefined;
            try r.io.randomSecure(&bytes);
            token = try a.dupe(u8, &std.fmt.bytesToHex(bytes, .lower));
            try cwd.writeFile(r.io, .{ .sub_path = token_file, .data = token, .flags = .{ .permissions = .fromMode(0o600) } });
        }
        r.lock();
        const set = l.m.setToken(token);
        r.unlock();
        try set;

        // It may be running: started earlier, or by a client over SSH.
        l.status("Looking for a running VS Code server on port {d}…", .{l.m.port});
        if (waitForServer(r.io, l.m.port, token, 300)) |_| return l.ready() else |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.OtherServer => return l.await(token),
            else => {},
        }
        const name = l.codeName();
        const code = r.find(a, name) catch |err| switch (err) {
            error.FileNotFound => return l.fail(null, "`{s}` isn't installed here (or isn't on the PATH). Install VS Code, then restart spaceherd.\n{s}", .{ name, try localHint(r, a) }),
            else => return err,
        };
        // serve-web logs its URL with the token, so the log is private.
        const log_path = try std.fs.path.joinZ(a, &.{ r.shared_dir, "serve-web.log" });
        const fd = std.c.open(log_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, @as(c_uint, 0o600));
        if (fd < 0) return error.CannotOpenLog;
        const log: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
        defer log.close(r.io);
        _ = std.c.fchmod(fd, 0o600);
        // In its own process group and never stopped by us: other clients may
        // be using this server, so it outlives the app.
        var child = std.process.spawn(r.io, .{
            .argv = &.{
                code,                            "serve-web",
                "--host",                        "127.0.0.1",
                "--port",                        try std.fmt.allocPrint(a, "{d}", .{l.m.port}),
                "--connection-token-file",       token_file,
                "--accept-server-license-terms",
            },
            .environ_map = &r.env,
            .stdin = .ignore,
            .stdout = .{ .file = log },
            .stderr = .{ .file = log },
            .pgid = 0,
        }) catch |err| return l.fail(null, "Couldn't run `{s}`: {t}", .{ name, err });
        l.status("Started `{s} serve-web`. Waiting for it on port {d}…\nLog: {s}", .{ name, l.m.port, log_path });
        try l.await(token);
        _ = try child.wait(r.io);
    }

    fn localHint(r: *Runtime, a: Allocator) ![]const u8 {
        if (platform == .mac) return text.codeInstallHint(a, "Darwin", "", false, "");
        const cwd: Io.Dir = .cwd();
        const release = cwd.readFileAlloc(r.io, "/etc/os-release", a, .limited(1 << 16)) catch "";
        var words: std.ArrayList(u8) = .empty;
        var it = mem.splitScalar(u8, release, '\n');
        while (it.next()) |line| for ([_][]const u8{ "ID=", "ID_LIKE=" }) |k| if (mem.startsWith(u8, line, k)) {
            try words.appendSlice(a, mem.trim(u8, line[k.len..], "\""));
            try words.append(a, ' ');
        };
        const snap = for ([_][]const u8{ "/usr/bin/snap", "/snap/bin" }) |p| {
            if (cwd.access(r.io, p, .{})) |_| break true else |_| {}
        } else false;
        return text.codeInstallHint(a, "Linux", words.items, snap, @tagName(@import("builtin").cpu.arch));
    }

    // SSH

    fn sshTask(l: *Link) Io.Cancelable!void {
        const target = json.str(l.m.def, "ssh") orelse "";
        var connected = false;
        while (true) {
            var arena: std.heap.ArenaAllocator = .init(l.r.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            l.status("Connecting to {s} over SSH…", .{target});
            const reason = l.connection(a, target, &connected) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => std.fmt.allocPrint(a, "SSH to {s} failed: {t}", .{ target, err }) catch "",
            };
            std.log.warn("[{s}] {s}", .{ l.m.id, reason });
            l.status("{s}\nTrying again in {d}s…", .{ reason, @divTrunc(l.retry_ms + 500, 1000) });
            try l.r.io.sleep(.fromMilliseconds(l.retry_ms), .awake);
            l.retry_ms = @min(l.retry_ms * 2, 30000);
        }
    }

    /// One SSH connection from start to end. Returns why it ended.
    fn connection(l: *Link, a: Allocator, target: []const u8, connected: *bool) ![]const u8 {
        const r = l.r;
        // The remote socket's path must be absolute, so the home directory
        // comes first. The hostname is what herdr puts in its title.
        if (l.m.home == null) {
            const info = try r.run(try sshArgs(a, l.m, &.{ "-o", "ConnectTimeout=10" }, "printf \"%s\\n%s\" \"$HOME\" \"$(hostname)\""), null);
            defer info.free(r.gpa);
            if (!info.ok) return std.fmt.allocPrint(a, "SSH to {s} failed: {s}", .{ target, mem.trim(u8, info.err, " \r\n") });
            var it = mem.splitScalar(u8, mem.trim(u8, info.out, " \r\n"), '\n');
            r.lock();
            defer r.unlock();
            try l.m.setHome(it.first());
            try r.core.learnHostname(l.m, it.next() orelse "");
        }
        const home = l.m.home.?;
        const session = json.str(l.m.def, "herdrSession") orelse "default";
        const socket = json.str(l.m.def, "remoteHerdrSocket") orelse if (mem.eql(u8, session, "default") or session.len == 0)
            try std.fmt.allocPrint(a, "{s}/.config/herdr/herdr.sock", .{home})
        else
            try std.fmt.allocPrint(a, "{s}/.config/herdr/sessions/{s}/herdr.sock", .{ home, session });
        const port = json.int(l.m.def, "remotePort") orelse 47800;
        const args = try a.dupe([]const u8, try sshArgs(a, l.m, &.{
            "-L", try std.fmt.allocPrint(a, "127.0.0.1:{d}:127.0.0.1:{d}", .{ l.m.port, port }),
            "-L", try std.fmt.allocPrint(a, "{s}:{s}", .{ l.socket, socket }),
        }, "exec \"${SHELL:-/bin/sh}\" -l -s"));
        args[0] = try r.find(a, "ssh");
        var child = try std.process.spawn(r.io, .{ .argv = args, .environ_map = &r.env, .stdin = .pipe, .stdout = .pipe, .stderr = .inherit });
        defer if (child.id != null) child.kill(r.io);
        // Waits for the server; ends with the connection.
        var waiting: Io.Group = .init;
        defer waiting.cancel(r.io);

        child.stdin.?.writeStreamingAll(r.io, try scripts.remote(a, port, l.codeName())) catch |err| if (err == error.Canceled) return error.Canceled;
        var lines: herdr.Lines = .{ .gpa = r.gpa };
        defer lines.deinit();
        var no_code: ?[]const u8 = null;
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = child.stdout.?.readStreaming(r.io, &.{&buf}) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => break,
            };
            try lines.add(buf[0..n]);
            while (lines.next()) |line| {
                // A login shell may print something before either.
                if (mem.indexOf(u8, line, "spaceherd-nocode:")) |i| no_code = try a.dupe(u8, line[i + 17 ..]);
                const i = mem.indexOf(u8, line, "spaceherd-ready:") orelse continue;
                const token = try a.dupe(u8, line[i + 16 ..]);
                // It goes into URLs and requests, so nothing but hex.
                const hex = for (token) |c| {
                    if (!std.ascii.isHex(c)) break false;
                } else token.len > 0;
                if (!hex) continue;
                l.retry_ms = 1000;
                r.lock();
                const set = l.m.setToken(token);
                if (l.m.vscode == .failed) l.m.resetVSCode();
                r.unlock();
                try set;
                if (!connected.*) {
                    connected.* = true;
                    try l.connectHerdr();
                } else l.m.wake.set(r.io);
                l.status("Connected to {s}. Waiting for its VS Code server (port {d})…\n" ++
                    "The first start downloads the server, which can take a minute.\n" ++
                    "Log on {s}: ~/.config/spaceherd/serve-web.log", .{ target, port, target });
                if (no_code) |info| {
                    var it = mem.splitScalar(u8, info, ':');
                    const system = it.first();
                    const distro = it.next() orelse "";
                    const snap = mem.eql(u8, it.next() orelse "", "snap");
                    const hint = try text.codeInstallHint(a, system, distro, snap, it.next() orelse "");
                    l.fail(.{ .host = target, .hint = hint }, "`{s}` isn't installed on {s} (or isn't on its login shell's PATH).", .{ l.codeName(), target });
                    no_code = null;
                } else try waiting.concurrent(r.io, await, .{ l, token });
            }
        }
        const term = try child.wait(r.io);
        return std.fmt.allocPrint(a, "SSH connection to {s} ended ({f}).", .{ target, term });
    }

    /// The button on the "isn't installed" page: downloads the standalone CLI
    /// on the machine and starts the server with it.
    fn downloadTask(l: *Link) Io.Cancelable!void {
        while (true) {
            try l.m.download.wait(l.r.io);
            l.m.download.reset();
            l.download() catch |err| {
                if (err == error.Canceled) return error.Canceled;
                l.fail(null, "Downloading VS Code's CLI failed: {t}", .{err});
            };
        }
    }

    fn download(l: *Link) !void {
        const r = l.r;
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const host = json.str(l.m.def, "ssh") orelse "";
        const port = json.int(l.m.def, "remotePort") orelse 47800;
        l.status("Downloading VS Code's CLI on {s}…\nFrom code.visualstudio.com into {s}", .{ host, scripts.cli_bin });
        const got = try r.runScript(l.m, scripts.download_cli, "");
        defer got.free(r.gpa);
        if (!got.ok) return l.fail(null, "Downloading VS Code's CLI on {s} failed: {s}", .{ host, mem.trim(u8, got.err, " \r\n") });
        l.status("Downloaded. Starting VS Code's server on {s}…\n" ++
            "The first start downloads the server, which can take a minute.\n" ++
            "Log on {s}: ~/.config/spaceherd/serve-web.log", .{ host, host });
        const line = try scripts.serveWebLine(a, port);
        const started = try r.runScript(l.m, try mem.concat(a, u8, &.{ "c=" ++ scripts.cli_bin ++ "\n", line, "\n" }), "");
        defer started.free(r.gpa);
        if (!started.ok) return l.fail(null, "Starting VS Code's server on {s} failed: {s}", .{ host, mem.trim(u8, started.err, " \r\n") });
        r.lock();
        const token = a.dupe(u8, l.m.token orelse "");
        r.unlock();
        try l.await(try token);
    }
};

/// Writes a file unless it already has this content.
pub fn installFile(r: *Runtime, a: Allocator, path: []const u8, data: []const u8, mode: std.posix.mode_t) !void {
    if (Io.Dir.cwd().readFileAlloc(r.io, path, a, .limited(1 << 20))) |old| {
        if (mem.eql(u8, old, data)) return;
    } else |err| if (err != error.FileNotFound) return err;
    try config.writeAtomic(a, r.io, path, data, mode);
}
