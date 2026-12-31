//! Parsing and formatting without I/O: titles, links, drops, keys, hosts.
//! Results are allocated in the arena passed in and may point into the input.
const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const json = @import("json.zig");
const Value = json.Value;

pub const Platform = enum { mac, linux };

/// Length of the whitespace character at the start of `s`, 0 if there is none.
/// The same characters as \s in JavaScript.
fn spaceLen(s: []const u8) usize {
    if (s.len == 0) return 0;
    if ((s[0] >= '\t' and s[0] <= '\r') or s[0] == ' ') return 1;
    if (s[0] < 0x80) return 0;
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 0;
    if (n > s.len) return 0;
    const c = std.unicode.utf8Decode(s[0..n]) catch return 0;
    return switch (c) {
        0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => n,
        else => 0,
    };
}

fn firstSpace(s: []const u8) ?usize {
    for (0..s.len) |i| if (spaceLen(s[i..]) > 0) return i;
    return null;
}

fn hasLineBreak(s: []const u8) bool {
    return mem.indexOfAny(u8, s, "\r\n") != null or mem.indexOf(u8, s, "\u{2028}") != null or mem.indexOf(u8, s, "\u{2029}") != null;
}

fn trim(s: []const u8) []const u8 {
    var a: usize = 0;
    while (spaceLen(s[a..]) > 0) a += spaceLen(s[a..]);
    var b = s.len;
    outer: while (b > a) {
        for (1..4) |n| if (b - a >= n and spaceLen(s[b - n .. b]) == n) {
            b -= n;
            continue :outer;
        };
        break;
    }
    return s[a..b];
}

fn isDigits(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return s.len > 0;
}

pub const Title = struct { host: []const u8, label: []const u8 };

/// herdr's window title, "{hostname}: {workspace}".
pub fn parseTitle(title: []const u8) ?Title {
    const i = firstSpace(title) orelse return null;
    if (i < 2 or title[i] != ' ' or title[i - 1] != ':') return null;
    const label = title[i + 1 ..];
    if (hasLineBreak(label)) return null;
    return .{ .host = title[0 .. i - 1], .label = label };
}

fn shortHost(h: []const u8) []const u8 {
    return h[0 .. mem.indexOfScalar(u8, h, '.') orelse h.len];
}

/// Whether `host` is one of `hostnames`, with or without its domain.
pub fn matchesHost(hostnames: []const []const u8, host: []const u8) bool {
    for (hostnames) |n| {
        if (std.ascii.eqlIgnoreCase(n, host) or std.ascii.eqlIgnoreCase(shortHost(n), shortHost(host))) return true;
    }
    return false;
}

/// "ssh://user@host:2222" or "user@host" -> "host"
pub fn sshHost(target: []const u8) []const u8 {
    var s = target;
    if (mem.startsWith(u8, s, "ssh://")) s = s[6..];
    if (mem.indexOfScalar(u8, s, '@')) |i| s = s[i + 1 ..];
    return s[0 .. mem.indexOfAny(u8, s, ":/") orelse s.len];
}

/// A label as a machine id: runs of other characters become "-".
pub fn machineId(arena: Allocator, label: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var gap = false;
    for (label) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-') {
            try out.append(arena, c);
            gap = false;
        } else if (!gap) {
            try out.append(arena, '-');
            gap = true;
        }
    }
    return out.items;
}

/// One value of a URL query, as URLSearchParams writes it.
fn queryEscape(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or mem.indexOfScalar(u8, "*-._", c) != null) {
            try w.writeByte(c);
        } else if (c == ' ') {
            try w.writeByte('+');
        } else try w.print("%{X:0>2}", .{c});
    }
}

pub fn vscodeUrl(arena: Allocator, port: i64, folder: []const u8, token: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(arena);
    try w.writer.print("http://127.0.0.1:{d}/?folder=", .{port});
    try queryEscape(&w.writer, folder);
    try w.writer.writeAll("&tkn=");
    try queryEscape(&w.writer, token);
    return w.written();
}

/// The folder in such a URL, also as VS Code writes it when it opens another.
/// Null without one, e.g. for a workspace file or an empty window.
pub fn urlFolder(arena: Allocator, url: []const u8) !?[]const u8 {
    const start = (mem.indexOfScalar(u8, url, '?') orelse return null) + 1;
    const end = mem.indexOfScalarPos(u8, url, start, '#') orelse url.len;
    var it = mem.splitScalar(u8, url[start..end], '&');
    while (it.next()) |field| {
        if (!mem.startsWith(u8, field, "folder=")) continue;
        const value = try arena.dupe(u8, field["folder=".len..]);
        mem.replaceScalar(u8, value, '+', ' ');
        const folder = std.Uri.percentDecodeInPlace(value);
        return if (mem.startsWith(u8, folder, "/")) folder else null;
    }
    return null;
}

/// As path.posix.normalize.
pub fn normalize(arena: Allocator, path: []const u8) ![]const u8 {
    if (path.len == 0) return ".";
    const absolute = path[0] == '/';
    var parts: std.ArrayList([]const u8) = .empty;
    var it = mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |p| {
        if (mem.eql(u8, p, ".")) continue;
        if (mem.eql(u8, p, "..")) {
            if (parts.items.len > 0 and !mem.eql(u8, parts.getLast(), "..")) {
                _ = parts.pop();
            } else if (!absolute) try parts.append(arena, p);
            continue;
        }
        try parts.append(arena, p);
    }
    const body = try mem.join(arena, "/", parts.items);
    if (body.len == 0) return if (absolute) "/" else if (path[path.len - 1] == '/') "./" else ".";
    return std.fmt.allocPrint(arena, "{s}{s}{s}", .{ if (absolute) "/" else "", body, if (path[path.len - 1] == '/') "/" else "" });
}

pub const Link = struct {
    url: ?[]const u8 = null,
    file: ?[]const u8 = null,
    line: ?u64 = null,
    column: ?u64 = null,

    /// "/abs/file.js:42:7", as VS Code's Quick Open takes it.
    pub fn target(l: Link, arena: Allocator) ![]const u8 {
        var w: std.Io.Writer.Allocating = .init(arena);
        try w.writer.writeAll(l.file.?);
        for ([_]?u64{ l.line, l.column }) |n| if (n) |x| if (x != 0) try w.writer.print(":{d}", .{x});
        return w.written();
    }
};

fn takeNumber(s: *[]const u8) ?u64 {
    const i = mem.lastIndexOfScalar(u8, s.*, ':') orelse return null;
    if (i == 0 or !isDigits(s.*[i + 1 ..])) return null;
    const n = std.fmt.parseInt(u64, s.*[i + 1 ..], 10) catch return null;
    s.* = s.*[0..i];
    return n;
}

/// What text clicked in herdr points at: a URL, or a file resolved from the
/// focused pane's directory. Null when it's neither.
pub fn parseLink(arena: Allocator, text: []const u8, cwd: ?[]const u8, home: ?[]const u8) !?Link {
    for ([_][]const u8{ "http://", "https://" }) |scheme| {
        if (mem.startsWith(u8, text, scheme) and text.len > scheme.len and firstSpace(text) == null) return .{ .url = text };
    }
    if (text.len == 0 or hasLineBreak(text)) return null;
    var file = text;
    const last = takeNumber(&file);
    const before = if (last != null) takeNumber(&file) else null;

    // A path, not a word: it has a slash or a file extension.
    if (mem.indexOfScalar(u8, file, '/') == null) {
        const dot = mem.lastIndexOfScalar(u8, file, '.') orelse return null;
        if (dot + 1 == file.len) return null;
        for (file[dot + 1 ..]) |c| if (!std.ascii.isAlphanumeric(c)) return null;
    }
    if (mem.startsWith(u8, file, "~/") and nonEmpty(home) != null) {
        file = try mem.concat(arena, u8, &.{ home.?, file[1..] });
    } else if (file[0] != '/') {
        const dir = nonEmpty(cwd) orelse return null;
        file = try normalize(arena, try mem.concat(arena, u8, &.{ dir, "/", file }));
    }
    return .{ .file = file, .line = before orelse last, .column = if (before != null) last else null };
}

pub fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const x = s orelse return null;
    return if (x.len > 0) x else null;
}

/// The decoded path of a URI such as "vscode-remote://127.0.0.1:47801/home/me/a%20b".
fn uriPath(arena: Allocator, uri: []const u8) ![]const u8 {
    const colon = mem.indexOfScalar(u8, uri, ':') orelse return error.InvalidUri;
    if (colon == 0) return error.InvalidUri;
    var rest = uri[colon + 1 ..];
    rest = rest[0 .. mem.indexOfAny(u8, rest, "?#") orelse rest.len];
    if (mem.startsWith(u8, rest, "//")) {
        const slash = mem.indexOfScalarPos(u8, rest, 2, '/') orelse return "";
        rest = rest[slash..];
    }
    if (rest.len > 0 and rest[0] == '/') {
        const had_slash = mem.endsWith(u8, rest, "/") or mem.endsWith(u8, rest, "/.") or mem.endsWith(u8, rest, "/..");
        // URLs keep empty segments, so only dot segments are resolved.
        var parts: std.ArrayList([]const u8) = .empty;
        var it = mem.splitScalar(u8, rest[1..], '/');
        while (it.next()) |p| {
            if (isDots(p, 1)) continue;
            if (isDots(p, 2)) {
                _ = parts.pop();
                continue;
            }
            try parts.append(arena, p);
        }
        if (had_slash and (parts.items.len == 0 or parts.getLast().len > 0)) try parts.append(arena, "");
        rest = try mem.concat(arena, u8, &.{ "/", try mem.join(arena, "/", parts.items) });
    }
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (rest[i] != '%') {
            try out.append(arena, rest[i]);
            continue;
        }
        if (i + 3 > rest.len) return error.InvalidUri;
        try out.append(arena, std.fmt.parseInt(u8, rest[i + 1 .. i + 3], 16) catch return error.InvalidUri);
        i += 2;
    }
    if (!std.unicode.utf8ValidateSlice(out.items)) return error.InvalidUri;
    return out.items;
}

fn isDots(p: []const u8, n: usize) bool {
    var rest = p;
    for (0..n) |_| {
        if (mem.startsWith(u8, rest, ".")) rest = rest[1..] else if (rest.len >= 3 and std.ascii.eqlIgnoreCase(rest[0..3], "%2e")) rest = rest[3..] else return false;
    }
    return rest.len == 0;
}

fn droppedUris(arena: Allocator, resources: []const u8) ![]const []const u8 {
    const v = try json.parse(arena, resources);
    if (v != .array) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    for (v.array.items) |u| {
        if (u != .string) return error.InvalidUri;
        try out.append(arena, try uriPath(arena, u.string));
    }
    return out.items;
}

/// Relative to `cwd` when inside it, otherwise unchanged.
fn relativeTo(arena: Allocator, cwd: ?[]const u8, file: []const u8) ![]const u8 {
    const dir = nonEmpty(cwd) orelse return file;
    if (file.len == 0 or file[0] != '/' or dir[0] != '/') return file;
    const from = mem.trimEnd(u8, try normalize(arena, dir), "/");
    const to = mem.trimEnd(u8, try normalize(arena, file), "/");
    if (mem.eql(u8, from, to)) return ".";
    if (to.len > from.len and mem.startsWith(u8, to, from) and to[from.len] == '/') return to[from.len + 1 ..];
    return file;
}

fn isPlain(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or mem.indexOfScalar(u8, "_@%+=:,./-", c) != null;
}

/// Backslashes before what the shell would split or expand, as terminals write
/// a dropped file. herdr reads these; it doesn't know a quote inside quotes.
pub fn escapePath(arena: Allocator, p: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (p) |c| {
        if (!isPlain(c) and c < 0x80) try out.append(arena, '\\');
        try out.append(arena, c);
    }
    return out.items;
}

/// Single quotes when the shell would split or expand the path.
fn quote(arena: Allocator, p: []const u8) ![]const u8 {
    const plain = for (p) |c| {
        if (!isPlain(c)) break false;
    } else p.len > 0;
    if (plain) return p;
    return mem.concat(arena, u8, &.{ "'", try mem.replaceOwned(u8, arena, p, "'", "'\\''"), "'" });
}

/// The text to paste for files dropped on herdr, or "" when there were none.
/// `resources` is VS Code's "ResourceURLs", `text` its fallback, and `files`
/// are local paths from outside the app.
pub fn dropText(arena: Allocator, resources: []const u8, text: []const u8, files: []const []const u8, cwd: ?[]const u8, home: ?[]const u8) ![]const u8 {
    var paths = files;
    if (paths.len == 0) paths = droppedUris(arena, resources) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => &.{},
    };
    if (paths.len == 0) {
        var out: std.ArrayList([]const u8) = .empty;
        var it = mem.splitScalar(u8, text, '\n');
        while (it.next()) |raw| {
            const line = trim(raw);
            if (mem.startsWith(u8, line, "/")) {
                try out.append(arena, line);
            } else if (mem.startsWith(u8, line, "~")) {
                try out.append(arena, if (nonEmpty(home)) |h| try mem.concat(arena, u8, &.{ h, line[1..] }) else line);
            }
        }
        paths = out.items;
    }
    var w: std.Io.Writer.Allocating = .init(arena);
    for (paths) |p| try w.writer.print("{s} ", .{try quote(arena, try relativeTo(arena, cwd, p))});
    return w.written();
}

/// The bytes that start a search in herdr: its prefix, its copy-mode key, "?".
/// Null when herdr's keys can't be typed that way.
pub fn findSequence(arena: Allocator, herdr_config: []const u8) !?[]const u8 {
    var prefix: []const u8 = "ctrl+b";
    var copy_mode: []const u8 = "prefix+[";
    var in_keys = false;
    var it = mem.splitScalar(u8, herdr_config, '\n');
    while (it.next()) |raw| {
        const line = trim(raw);
        if (line.len > 2 and line[0] == '[' and mem.indexOfScalar(u8, line, ']') == line.len - 1) {
            in_keys = mem.eql(u8, trim(line[1 .. line.len - 1]), "keys");
            continue;
        }
        if (!in_keys) continue;
        for ([_][]const u8{ "prefix", "copy_mode" }, [_]*[]const u8{ &prefix, &copy_mode }) |name, dest| {
            if (!mem.startsWith(u8, line, name)) continue;
            var rest = trim(line[name.len..]);
            if (!mem.startsWith(u8, rest, "=")) continue;
            rest = trim(rest[1..]);
            if (mem.startsWith(u8, rest, "[")) rest = trim(rest[1..]);
            if (!mem.startsWith(u8, rest, "\"")) continue;
            const end = mem.indexOfScalarPos(u8, rest, 1, '"') orelse continue;
            if (end > 1) dest.* = rest[1..end];
        }
    }
    if (prefix.len != 6 or !std.ascii.startsWithIgnoreCase(prefix, "ctrl+") or !std.ascii.isAlphabetic(prefix[5])) return null;
    if (!mem.startsWith(u8, copy_mode, "prefix+")) return null;
    const key = copy_mode[7..];
    if ((std.unicode.utf8CountCodepoints(key) catch 0) != 1) return null;
    return try std.fmt.allocPrint(arena, "{c}{s}?", .{ std.ascii.toLower(prefix[5]) - 96, key });
}

pub const Mods = struct { ctrl: bool = false, alt: bool = false, shift: bool = false, cmd: bool = false };

/// The unshifted key on a US layout for a physical key ("KeyP" -> "p"), lower case.
fn physicalKey(buf: []u8, code: []const u8) []const u8 {
    if (code.len == 4 and mem.startsWith(u8, code, "Key") and std.ascii.isUpper(code[3])) return std.ascii.lowerString(buf, code[3..]);
    if (code.len == 6 and mem.startsWith(u8, code, "Digit") and std.ascii.isDigit(code[5])) return code[5..];
    const names = [_][]const u8{ "Backquote", "Minus", "Equal", "BracketLeft", "BracketRight", "Backslash", "Semicolon", "Quote", "Comma", "Period", "Slash" };
    for (names, 0..) |n, i| if (mem.eql(u8, n, code)) return "`-=[]\\;',./"[i .. i + 1];
    return std.ascii.lowerString(buf, code[0..@min(code.len, buf.len)]);
}

/// Keys that go to VS Code when pressed in herdr, as from VS Code's own
/// terminal (see src/main/shortcuts.js for which and why). `code` is the
/// physical key as in the DOM's KeyboardEvent.code.
pub fn forwardsToVSCode(code: []const u8, mods: Mods, platform: Platform) bool {
    for ([_][]const u8{ "Meta", "Control", "Shift", "Alt", "OS" }) |m| if (mem.startsWith(u8, code, m)) return false;
    var key_buf: [32]u8 = undefined;
    var buf: [64]u8 = undefined;
    const chord = std.fmt.bufPrint(&buf, "{s}{s}{s}{s}{s}", .{
        if (mods.ctrl) "ctrl+" else "",
        if (mods.alt) "alt+" else "",
        if (mods.shift) "shift+" else "",
        if (mods.cmd) "cmd+" else "",
        physicalKey(&key_buf, code),
    }) catch return false;
    return switch (platform) {
        .mac => mods.cmd and !mods.ctrl and !mac_keep.has(chord),
        .linux => linux_forward.has(chord),
    };
}

const linux_forward = std.StaticStringMap(void).initComptime(.{
    .{"ctrl+p"},         .{"ctrl+e"},      .{"ctrl+shift+p"},  .{"f1"},      .{"ctrl+j"}, .{"ctrl+tab"},
    .{"ctrl+shift+tab"}, .{"ctrl+pageup"}, .{"ctrl+pagedown"}, .{"ctrl+1"},  .{"ctrl+2"}, .{"ctrl+3"},
    .{"ctrl+4"},         .{"ctrl+5"},      .{"ctrl+6"},        .{"ctrl+7"},  .{"ctrl+8"}, .{"ctrl+shift+b"},
    .{"f5"},             .{"shift+f5"},    .{"ctrl+shift+f5"}, .{"ctrl+f5"}, .{"f6"},     .{"f10"},
    .{"shift+f11"},
});

const mac_keep = std.StaticStringMap(void).initComptime(.{
    .{"cmd+c"}, .{"cmd+v"},   .{"cmd+x"}, .{"cmd+q"},         .{"cmd+w"},          .{"cmd+h"},         .{"alt+cmd+h"},
    .{"cmd+m"}, .{"cmd+tab"}, .{"cmd+`"}, .{"cmd+arrowleft"}, .{"cmd+arrowright"}, .{"cmd+backspace"}, .{"cmd+k"},
    .{"cmd+f"}, .{"cmd+a"},   .{"cmd+="}, .{"shift+cmd+="},   .{"cmd+-"},          .{"cmd+0"},
});

pub const Alert = struct { title: []const u8, body: []const u8 };

/// herdr's own notifications: OSC 9 is "body" (herdr sends "title: body"),
/// OSC 777 is "notify;title;body".
pub fn parseOsc(code: u32, payload: []const u8) ?Alert {
    if (code == 777) {
        var it = mem.splitScalar(u8, payload, ';');
        if (!mem.eql(u8, it.first(), "notify")) return null;
        return .{ .title = it.next() orelse "", .body = it.next() orelse "" };
    }
    const i = mem.indexOf(u8, payload, ": ") orelse 0;
    return if (i > 0) .{ .title = payload[0..i], .body = payload[i + 2 ..] } else .{ .title = payload, .body = "" };
}

/// How to get VS Code's `code` command on a machine, from `uname -s`, the ID
/// and ID_LIKE words of /etc/os-release, whether snap is there, and `uname -m`.
pub fn codeInstallHint(arena: Allocator, system: []const u8, distro: []const u8, snap: bool, arch: []const u8) ![]const u8 {
    const has = struct {
        fn has(words: []const u8, names: []const []const u8) bool {
            var it = mem.tokenizeAny(u8, words, " \t\r\n");
            while (it.next()) |w| for (names) |n| if (std.ascii.eqlIgnoreCase(w, n)) return true;
            return false;
        }
    }.has;
    const snap_cmd = "sudo snap install code --classic";
    if (std.ascii.findIgnoreCase(system, "darwin") != null) return "On macOS: brew install --cask visual-studio-code";
    if (has(distro, &.{ "debian", "ubuntu" })) {
        const debs = std.StaticStringMap([]const u8).initComptime(.{ .{ "x86_64", "x64" }, .{ "amd64", "x64" }, .{ "aarch64", "arm64" }, .{ "arm64", "arm64" }, .{ "armv7l", "armhf" } });
        const apt = if (debs.get(arch)) |deb|
            try std.fmt.allocPrint(arena, "curl -fL \"https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-{s}\" -o /tmp/code.deb && sudo apt install -y /tmp/code.deb", .{deb})
        else
            "install the .deb from https://code.visualstudio.com/download with sudo apt install ./code_*.deb";
        return if (snap) std.fmt.allocPrint(arena, "With snap: {s}\nOr with apt: {s}", .{ snap_cmd, apt }) else std.fmt.allocPrint(arena, "With apt: {s}", .{apt});
    }
    if (has(distro, &.{ "arch", "manjaro", "endeavouros" })) return "On Arch: yay -S visual-studio-code-bin (from the AUR)";
    if (snap) return "With snap: " ++ snap_cmd;
    if (has(distro, &.{ "fedora", "rhel", "centos" })) return "On Fedora/RHEL: add Microsoft's repository and dnf install code, see https://code.visualstudio.com/docs/setup/linux";
    return "Download it from https://code.visualstudio.com/download";
}

pub const OpenRequest = struct { id: []const u8, kind: u8, path: []const u8, tokens: usize };

/// The request `spaceherd open` leaves in a pane's tokens (see
/// src/main/spaceherd-cli.sh), or null.
pub fn openRequest(arena: Allocator, pane: ?Value) !?OpenRequest {
    const tokens = json.get(pane, "tokens") orelse return null;
    const id = nonEmpty(json.str(tokens, "spaceherd_id")) orelse return null;
    var data: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    var name: [32]u8 = undefined;
    while (json.str(tokens, std.fmt.bufPrint(&name, "spaceherd_{d}", .{n}) catch unreachable)) |part| : (n += 1) try data.appendSlice(arena, part);
    const decoder = std.base64.standard.Decoder;
    const out = try arena.alloc(u8, decoder.calcSizeForSlice(data.items) catch return null);
    decoder.decode(out, data.items) catch return null;
    if (out.len < 3 or (out[0] != 'f' and out[0] != 'd') or out[1] != ':' or out[2] != '/') return null;
    return .{ .id = id, .kind = out[0], .path = out[2..], .tokens = n };
}

/// The folder a space belongs to: the cwd of the first pane in its first tab,
/// which is where the workspace was created.
pub fn workspaceFolder(snapshot: Value, workspace_id: []const u8) ?[]const u8 {
    // Tabs in order of their number; stable for equal numbers.
    var after: ?struct { number: i64, index: usize } = null;
    while (true) {
        var best: ?struct { number: i64, index: usize, tab: Value } = null;
        for (json.items(snapshot, "tabs"), 0..) |tab, i| {
            if (!mem.eql(u8, json.str(tab, "workspace_id") orelse "", workspace_id)) continue;
            const number = json.int(tab, "number") orelse 0;
            if (after) |a| if (number < a.number or (number == a.number and i <= a.index)) continue;
            if (best == null or number < best.?.number) best = .{ .number = number, .index = i, .tab = tab };
        }
        const b = best orelse return null;
        const tab_id = json.str(b.tab, "tab_id") orelse "";
        for (json.items(snapshot, "panes")) |pane| {
            if (!mem.eql(u8, json.str(pane, "tab_id") orelse "", tab_id)) continue;
            if (nonEmpty(json.str(pane, "cwd"))) |cwd| return cwd;
            break;
        }
        after = .{ .number = b.number, .index = b.index };
    }
}

/// Reads row `y` of the terminal into `cells`: the first character of each
/// cell, 0 for one that was never drawn. False when there is no such row.
pub const RowReader = struct {
    context: ?*anyopaque,
    read: *const fn (context: ?*anyopaque, y: u32, cells: [*]u32) callconv(.c) bool,
};

/// The URL or file path under a cell of herdr's screen, or null. herdr draws
/// each row of a pane on its own, so a path that wrapped is just two rows
/// here: a run of link characters that reaches the pane's right edge continues
/// at the start of the next row (after any indent), and the other way round.
pub fn linkAt(arena: Allocator, reader: RowReader, cols: u32, rows: u32, x: u32, y: u32) !?[]const u8 {
    if (x >= cols or y >= rows) return null;
    const row = try arena.alloc(u32, cols);
    const other = try arena.alloc(u32, cols);
    if (!reader.read(reader.context, y, row.ptr) or !isLinkChar(row[x])) return null;
    // The pane: between the borders herdr draws, or the window's edges.
    var left = x;
    while (left > 0 and !isBorder(row[left - 1])) left -= 1;
    var right = x;
    while (right < cols - 1 and !isBorder(row[right + 1])) right += 1;
    var start = x;
    while (start > left and isLinkChar(row[start - 1])) start -= 1;
    var end = x;
    while (end < right and isLinkChar(row[end + 1])) end += 1;

    var out: std.ArrayList(u8) = .empty;
    try addCells(arena, &out, 0, row[start .. end + 1]);
    var r = y + 1;
    while (end == right and r < rows) : (r += 1) {
        if (!reader.read(reader.context, r, other.ptr)) break;
        var i = left;
        while (i <= right and other[i] == ' ') i += 1;
        if (i > right or !isLinkChar(other[i])) break;
        end = i;
        while (end < right and isLinkChar(other[end + 1])) end += 1;
        try addCells(arena, &out, out.items.len, other[i .. end + 1]);
    }
    r = y;
    while (r > 0) {
        r -= 1;
        // `row` is the row below `r`: the run must start it, after its indent.
        var i = left;
        while (i < start and row[i] == ' ') i += 1;
        if (i != start) break;
        if (!reader.read(reader.context, r, row.ptr) or !isLinkChar(row[right])) break;
        start = right;
        while (start > left and isLinkChar(row[start - 1])) start -= 1;
        try addCells(arena, &out, 0, row[start .. right + 1]);
    }
    // Punctuation after a link in a sentence isn't part of it.
    const found = mem.trimEnd(u8, out.items, ".,;:!?");
    if (mem.startsWith(u8, found, "http://") or mem.startsWith(u8, found, "https://")) return found;
    var file = found;
    for (0..2) |_| {
        const i = mem.lastIndexOfScalar(u8, file, ':') orelse break;
        if (!isDigits(file[i + 1 ..])) break;
        file = file[0..i];
    }
    if (mem.indexOfScalar(u8, file, '/') != null) return found;
    const dot = mem.lastIndexOfScalar(u8, file, '.') orelse return null;
    if (dot + 1 == file.len) return null;
    for (file[dot + 1 ..]) |c| if (!std.ascii.isAlphanumeric(c)) return null;
    return found;
}

fn isLinkChar(c: u32) bool {
    if (c == 0 or c > 127) return false;
    return std.ascii.isAlphanumeric(@intCast(c)) or mem.indexOfScalar(u8, "_.~-/+@%=:#?&!$*,;", @intCast(c)) != null;
}

/// Box drawing characters.
fn isBorder(c: u32) bool {
    return c >= 0x2500 and c <= 0x257f;
}

/// Inserts link characters, which are all ASCII.
fn addCells(arena: Allocator, out: *std.ArrayList(u8), at: usize, cells: []const u32) !void {
    const to = try out.addManyAt(arena, at, cells.len);
    for (to, cells) |*t, c| t.* = @intCast(c);
}
