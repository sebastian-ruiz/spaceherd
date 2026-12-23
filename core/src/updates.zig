//! Updates from GitHub Releases, without an Apple Developer ID: as in the
//! Electron app, a download only counts with our own Ed25519 signature
//! (scripts/sign-update.js). The native apps' releases have tags of their own,
//! native-v1.2.3, so the Electron app's updater never sees them.
//!
//! On macOS the app replaces its bundle. On Linux, apt installs the .deb, for
//! which the system asks for a password.
const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const herdr = @import("herdr.zig");
const Runtime = @import("runtime.zig").Runtime;

const releases_url = "https://api.github.com/repos/sebastian-ruiz/spaceherd/releases?per_page=50";
const tag_prefix = "native-v";
/// The public half of the key releases are signed with (update-signature.js).
const release_key = "4smKm5RQU4qDkgG/6RfXRclrZAx3ssxfqxnPWzGupq0=";
const first_check_ms = 10 * 1000;
const check_every_ms = 6 * 60 * 60 * 1000;
const is_mac = @import("builtin").os.tag == .macos;
/// Ends the name of the file for this system.
const file_suffix = if (is_mac) "-mac.zip" else "-linux-" ++ switch (@import("builtin").cpu.arch) {
    .x86_64 => "amd64",
    else => "arm64",
} ++ ".deb";

pub const Options = struct {
    version: []const u8,
    /// What to replace and start again: the .app, or the program on Linux.
    target: []const u8,
    // For the tests.
    url: ?[]const u8 = null,
    key: ?[]const u8 = null,
    first_check_ms: i64 = first_check_ms,
};

pub const Updates = struct {
    r: *Runtime,
    arena: std.heap.ArenaAllocator,
    version: []const u8,
    target: []const u8,
    url: []const u8,
    key: []const u8,
    first_check_ms: i64,
    automatic: enum { off, notify, auto },
    wake: Io.Event = .unset,
    /// What the user asked for, under the core's lock.
    request: enum { none, check, restart } = .none,
    busy: bool = false,
    status: enum { idle, checking, available, downloading, ready } = .idle,
    /// The version `status` is about.
    found: []const u8 = "",
    /// The verified download: an .app or a .deb, in `folder`.
    ready_path: []const u8 = "",
    folder: []const u8 = "",
    told: []const u8 = "",

    pub fn start(r: *Runtime, o: Options) !void {
        const u = try r.gpa.create(Updates);
        errdefer r.gpa.destroy(u);
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const mode = json.str(r.core.config, "updates") orelse "notify";
        u.* = .{
            .r = r,
            .version = try a.dupe(u8, o.version),
            .target = try a.dupe(u8, o.target),
            .url = try a.dupe(u8, o.url orelse releases_url),
            .key = try a.dupe(u8, o.key orelse release_key),
            .first_check_ms = o.first_check_ms,
            .automatic = if (mem.eql(u8, mode, "off")) .off else if (mem.eql(u8, mode, "auto")) .auto else .notify,
            .arena = arena,
        };
        try r.tasks.concurrent(r.io, task, .{u});
        r.updates = u;
    }

    /// After the tasks have ended. An update that is ready is put in place,
    /// where that needs no password.
    pub fn deinit(u: *Updates) void {
        if (is_mac and u.status == .ready) u.replaceBundle() catch |err| std.log.warn("installing the update: {t}", .{err});
        u.removeFolder();
        u.arena.deinit();
        u.r.gpa.destroy(u);
    }

    /// "Check for Updates…", and "Update to …", in the menu.
    pub fn check(u: *Updates) void {
        u.ask(.check);
    }
    /// Installs the update that is ready. A "quit" event follows, and the new
    /// version starts once the app has ended.
    pub fn restart(u: *Updates) void {
        u.ask(.restart);
    }
    fn ask(u: *Updates, what: @TypeOf(u.request)) void {
        u.r.lock();
        defer u.r.unlock();
        if (u.busy) return;
        u.request = what;
        u.wake.set(u.r.io);
    }

    fn task(u: *Updates) Io.Cancelable!void {
        const io = u.r.io;
        var wait = u.first_check_ms;
        while (true) {
            const timeout: Io.Timeout = if (u.automatic == .off) .none else herdr.after(io, wait);
            u.wake.waitTimeout(io, timeout) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => return error.Canceled,
            };
            wait = check_every_ms;
            u.r.lock();
            u.wake.reset();
            const request = u.request;
            u.request = .none;
            u.busy = true;
            u.r.unlock();
            (if (request == .restart) u.install() else u.look(request == .check)) catch |err| if (err == error.Canceled) return error.Canceled;
            u.r.lock();
            u.busy = false;
            u.r.unlock();
        }
    }

    // Checking and downloading

    fn look(u: *Updates, manual: bool) !void {
        if (u.status == .ready) return if (manual) u.offerRestart();
        // Quiet checks keep the menu as it is, an available update included.
        const before = u.status;
        var arena: std.heap.ArenaAllocator = .init(u.r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var detail: []const u8 = "";
        u.find(a, manual, &detail) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            std.log.warn("update: {t} {s}", .{ err, detail });
            u.removeFolder();
            try u.set(if (!manual and before == .available) .available else .idle, u.found);
            if (manual) try u.message("Could not check for updates.", if (detail.len > 0) detail else @errorName(err), false);
        };
    }

    const Release = struct { version: []const u8, name: []const u8, url: []const u8, signature_url: []const u8 };

    fn find(u: *Updates, a: Allocator, manual: bool, detail: *[]const u8) !void {
        if (manual) try u.set(.checking, "");
        const list = try u.run(a, detail, &.{ "curl", "-fsSL", "--max-time", "30", "-H", "Accept: application/vnd.github+json", u.url });
        const new = newest(a, try json.parse(a, list)) catch return error.BadReleaseList;
        if (new == null or !newer(new.?.version, u.version)) {
            try u.set(.idle, "");
            if (manual) try u.message(try std.fmt.allocPrint(a, "Spaceherd {s} is the latest version.", .{u.version}), "", false);
            return;
        }
        const release = new.?;
        if (!manual and u.automatic != .auto) return u.set(.available, release.version);
        if (is_mac) if (u.cannotReplace()) |why| {
            try u.set(.idle, "");
            const title = try std.fmt.allocPrint(a, "Spaceherd {s} is available.", .{release.version});
            if (manual) return u.message(title, why, false);
            return u.tell(release.version, title, why);
        };
        try u.set(.downloading, release.version);
        try u.download(a, release, detail);
        try u.set(.ready, release.version);
        if (manual) return u.offerRestart();
        try u.tell(release.version, try std.fmt.allocPrint(a, "Spaceherd {s} is ready", .{release.version}), if (is_mac)
            "It installs when you quit. Your spaces and agents keep running."
        else
            "Restart to Update is in the menu. Your spaces and agents keep running.");
    }

    /// The newest release with a file for this system and its signature.
    fn newest(a: Allocator, list: json.Value) !?Release {
        if (list != .array) return error.NotAList;
        var best: ?Release = null;
        for (list.array.items) |entry| {
            const tag = json.str(entry, "tag_name") orelse continue;
            if (!mem.startsWith(u8, tag, tag_prefix) or json.boolean(entry, "draft")) continue;
            const version = tag[tag_prefix.len..];
            if (!isVersion(version) or (best != null and !newer(version, best.?.version))) continue;
            for (json.items(entry, "assets")) |file| {
                const name = json.str(file, "name") orelse continue;
                if (!mem.endsWith(u8, name, file_suffix) or mem.indexOfScalar(u8, name, '/') != null) continue;
                const signature_name = try mem.concat(a, u8, &.{ name, ".sig" });
                const signature_url = for (json.items(entry, "assets")) |other| {
                    if (mem.eql(u8, json.str(other, "name") orelse "", signature_name)) break json.str(other, "browser_download_url");
                } else null;
                // Not inside the literal: that would change `best` first.
                const url = json.str(file, "browser_download_url") orelse continue;
                const signed_by = signature_url orelse continue;
                best = .{ .version = version, .name = name, .url = url, .signature_url = signed_by };
            }
        }
        return best;
    }

    fn download(u: *Updates, a: Allocator, release: Release, detail: *[]const u8) !void {
        const io = u.r.io;
        const cwd: Io.Dir = .cwd();
        u.removeFolder();
        var random: [8]u8 = undefined;
        try io.randomSecure(&random);
        const base = if (u.r.env.get("TMPDIR")) |t| (if (t.len > 0) t else "/tmp") else "/tmp";
        const folder = try std.fs.path.join(u.arena.allocator(), &.{ base, try mem.concat(a, u8, &.{ "spaceherd-update-", &std.fmt.bytesToHex(random, .lower) }) });
        try cwd.createDir(io, folder, .fromMode(0o700));
        u.folder = folder;
        const file = try std.fs.path.join(a, &.{ folder, release.name });
        // Gives up on a download that stalls for a minute.
        _ = try u.run(a, detail, &.{ "curl", "-fsSL", "--connect-timeout", "30", "--speed-limit", "1000", "--speed-time", "60", "-o", file, release.url });
        const signature = try u.run(a, detail, &.{ "curl", "-fsSL", "--max-time", "60", release.signature_url });
        verify(a, u.key, release.version, release.name, &try sha512(io, file), signature) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            detail.* = try mem.concat(a, u8, &.{ release.name, ": the signature isn't right, so it wasn't installed." });
            return error.BadSignature;
        };
        if (!is_mac) {
            u.ready_path = try u.arena.allocator().dupe(u8, file);
            return;
        }
        const unpacked = try std.fs.path.join(a, &.{ folder, "unpacked" });
        _ = try u.run(a, detail, &.{ "ditto", "-x", "-k", file, unpacked });
        const bundle = bundle: {
            var dir = try cwd.openDir(io, unpacked, .{ .iterate = true });
            defer dir.close(io);
            var it = dir.iterate();
            while (try it.next(io)) |e| if (mem.endsWith(u8, e.name, ".app")) break :bundle try a.dupe(u8, e.name);
            return error.NoAppInside;
        };
        const app = try std.fs.path.join(u.arena.allocator(), &.{ unpacked, bundle });
        _ = try u.run(a, detail, &.{ "codesign", "--verify", "--deep", "--strict", app });
        cwd.deleteFile(io, file) catch {};
        u.ready_path = app;
    }

    // Installing

    fn install(u: *Updates) !void {
        if (u.status != .ready) return;
        var arena: std.heap.ArenaAllocator = .init(u.r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var detail: []const u8 = "";
        u.installAndRelaunch(a, &detail) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            std.log.warn("installing the update: {t} {s}", .{ err, detail });
            if (err == error.Dismissed) return; // the password prompt
            try u.message("Could not install the update.", if (detail.len > 0) detail else @errorName(err), false);
        };
    }

    fn installAndRelaunch(u: *Updates, a: Allocator, detail: *[]const u8) !void {
        const r = u.r;
        if (is_mac) try u.replaceBundle() else {
            const argv = [_][]const u8{ "pkexec", "/usr/bin/apt-get", "install", "-y", "-o", "Dpkg::Options::=--force-confold", u.ready_path };
            const result = try r.run(&argv, null);
            defer result.free(r.gpa);
            if (result.code == 126) return error.Dismissed;
            if (!result.ok) {
                detail.* = try std.fmt.allocPrint(a, "{s}\n\nTo install it yourself: sudo apt install {s}", .{ mem.trim(u8, result.err, " \r\n"), u.ready_path });
                return error.InstallFailed;
            }
        }
        u.status = .idle;
        // Only one spaceherd can run, so the new one waits for this one.
        const pid = try std.fmt.allocPrint(a, "{d}", .{std.c.getpid()});
        const open = if (is_mac) "exec /usr/bin/open -n \"$2\"" else "exec \"$2\"";
        _ = try std.process.spawn(r.io, .{
            .argv = &.{ "/bin/sh", "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; " ++ open, "sh", pid, u.target },
            .environ_map = &r.env,
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .pgid = 0,
        });
        try u.emit(.{ .event = "quit" });
    }

    /// What the running app has open stays valid.
    fn replaceBundle(u: *Updates) !void {
        const io = u.r.io;
        const cwd: Io.Dir = .cwd();
        var arena: std.heap.ArenaAllocator = .init(u.r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const old = try std.fmt.allocPrint(a, "{s}.old-{d}", .{ u.target, std.c.getpid() });
        try Io.Dir.rename(cwd, u.target, cwd, old, io);
        errdefer {
            cwd.deleteTree(io, u.target) catch {};
            Io.Dir.rename(cwd, old, cwd, u.target, io) catch |err| std.log.err("putting the old version back: {t}", .{err});
        }
        var detail: []const u8 = "";
        _ = try u.run(a, &detail, &.{ "ditto", u.ready_path, u.target });
        cwd.deleteTree(io, old) catch {};
        u.status = .idle;
    }

    /// An app that was just downloaded runs from a read-only copy, and one
    /// opened from the .dmg is read-only too.
    fn cannotReplace(u: *Updates) ?[]const u8 {
        const t = u.target;
        if (mem.indexOf(u8, t, "/AppTranslocation/") != null or mem.startsWith(u8, t, "/Volumes/"))
            return "Move Spaceherd to the Applications folder and open it from there to update it.";
        const cwd: Io.Dir = .cwd();
        for ([_][]const u8{ std.fs.path.dirname(t) orelse "/", t }) |p|
            cwd.access(u.r.io, p, .{ .write = true }) catch return "Spaceherd can't replace itself where it is.";
        return null;
    }

    fn removeFolder(u: *Updates) void {
        if (u.folder.len > 0) Io.Dir.cwd().deleteTree(u.r.io, u.folder) catch {};
        u.folder = "";
    }

    /// Runs a program and gives what it wrote. When it fails, `detail` says why.
    fn run(u: *Updates, a: Allocator, detail: *[]const u8, argv: []const []const u8) ![]const u8 {
        const result = try u.r.run(argv, null);
        defer result.free(u.r.gpa);
        if (!result.ok) {
            detail.* = try a.dupe(u8, mem.trim(u8, result.err, " \r\n"));
            return error.ProgramFailed;
        }
        return a.dupe(u8, result.out);
    }

    // Telling the app

    fn emit(u: *Updates, event: anytype) !void {
        const r = u.r;
        const e = try json.write(r.gpa, event);
        r.lock();
        defer r.unlock();
        r.core.events.append(r.gpa, e) catch |err| {
            r.gpa.free(e);
            return err;
        };
    }
    fn set(u: *Updates, status: @TypeOf(u.status), version: []const u8) !void {
        u.status = status;
        if (version.ptr != u.found.ptr) u.found = try u.arena.allocator().dupe(u8, version);
        try u.emit(.{ .event = "update", .status = @tagName(status), .version = u.found });
    }
    fn message(u: *Updates, title: []const u8, detail: []const u8, can_restart: bool) !void {
        try u.emit(.{ .event = "update_message", .text = title, .detail = detail, .restart = can_restart });
    }
    fn offerRestart(u: *Updates) !void {
        var buf: [100]u8 = undefined;
        try u.message(
            std.fmt.bufPrint(&buf, "Spaceherd {s} is ready to install.", .{u.found}) catch "An update is ready to install.",
            "Restart now? Your herdr spaces, agents and VS Code servers keep running.",
            true,
        );
    }
    /// A notification, once for each version.
    fn tell(u: *Updates, version: []const u8, title: []const u8, body: []const u8) !void {
        if (mem.eql(u8, u.told, version)) return;
        u.told = try u.arena.allocator().dupe(u8, version);
        try u.emit(.{ .event = "notify", .title = title, .body = body });
    }
};

/// Digits and dots only: it goes into file names and messages.
fn isVersion(v: []const u8) bool {
    if (v.len == 0 or v.len > 30) return false;
    for (v) |c| if (!std.ascii.isDigit(c) and c != '.') return false;
    return true;
}

fn newer(x: []const u8, y: []const u8) bool {
    var i = mem.splitScalar(u8, x, '.');
    var j = mem.splitScalar(u8, y, '.');
    while (true) {
        const p = i.next();
        const q = j.next();
        if (p == null and q == null) return false;
        const m = std.fmt.parseInt(u32, p orelse "0", 10) catch 0;
        const n = std.fmt.parseInt(u32, q orelse "0", 10) catch 0;
        if (m != n) return m > n;
    }
}

fn sha512(io: Io, path: []const u8) ![64]u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var hash: std.crypto.hash.sha2.Sha512 = .init(.{});
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = file.readStreaming(io, &.{&buf}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        hash.update(buf[0..n]);
    }
    return hash.finalResult();
}

/// The signature covers the version and the name too, so an older file can't
/// pass for a newer version.
fn verify(a: Allocator, key: []const u8, version: []const u8, name: []const u8, hash: *const [64]u8, signature: []const u8) !void {
    const Ed25519 = std.crypto.sign.Ed25519;
    const base64 = std.base64.standard;
    var key_bytes: [32]u8 = undefined;
    if (try base64.Decoder.calcSizeForSlice(key) != key_bytes.len) return error.BadKey;
    try base64.Decoder.decode(&key_bytes, key);
    var signature_bytes: [64]u8 = undefined;
    const trimmed = mem.trim(u8, signature, " \r\n");
    if (try base64.Decoder.calcSizeForSlice(trimmed) != signature_bytes.len) return error.BadSignature;
    try base64.Decoder.decode(&signature_bytes, trimmed);
    var hash_text: [88]u8 = undefined;
    const signed = try std.fmt.allocPrint(a, "spaceherd-update:1:{s}:{s}:{s}", .{ version, name, base64.Encoder.encode(&hash_text, hash) });
    try Ed25519.Signature.fromBytes(signature_bytes).verify(signed, try .fromBytes(key_bytes));
}
