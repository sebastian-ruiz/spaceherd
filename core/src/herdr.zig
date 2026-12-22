//! Client for herdr's socket: JSON lines over a unix socket. A request uses a
//! short connection of its own; events come over one that stays open.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const Value = json.Value;

const request_timeout_ms = 5000;

pub fn after(io: Io, ms: i64) Io.Timeout {
    return .{ .deadline = .fromNow(io, .{ .raw = .fromMilliseconds(ms), .clock = .awake }) };
}

/// Reads some bytes, or gives up at `timeout`. 0 means the other side closed.
pub fn readSome(io: Io, stream: Io.net.Stream, buf: []u8, timeout: Io.Timeout) !usize {
    var data = [_][]u8{buf};
    const result = try io.operateTimeout(.{ .net_read = .{ .socket_handle = stream.socket.handle, .data = &data } }, timeout);
    return (try result.net_read).data_len;
}

pub fn writeAll(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var buf: [1024]u8 = undefined;
    var w: Io.net.Stream.Writer = .init(stream, io, &buf);
    try w.interface.writeAll(bytes);
    try w.interface.flush();
}

/// Collects bytes into lines.
pub const Lines = struct {
    gpa: Allocator,
    buf: std.ArrayList(u8) = .empty,
    start: usize = 0,

    pub fn deinit(l: *Lines) void {
        l.buf.deinit(l.gpa);
    }

    pub fn add(l: *Lines, bytes: []const u8) !void {
        if (l.start > 0) {
            l.buf.replaceRangeAssumeCapacity(0, l.start, &.{});
            l.start = 0;
        }
        try l.buf.appendSlice(l.gpa, bytes);
    }

    /// The next whole line, valid until `add`.
    pub fn next(l: *Lines) ?[]const u8 {
        const rest = l.buf.items[l.start..];
        const i = std.mem.indexOfScalar(u8, rest, '\n') orelse return null;
        l.start += i + 1;
        return rest[0..i];
    }
};

/// Sends one request and returns the line that answers it.
fn exchange(gpa: Allocator, io: Io, path: []const u8, method: []const u8, params: []const u8) ![]u8 {
    const timeout = after(io, request_timeout_ms);
    const address = try Io.net.UnixAddress.init(path);
    const stream = try address.connect(io);
    defer stream.close(io);
    const line = try std.fmt.allocPrint(gpa, "{{\"id\":\"core\",\"method\":\"{s}\",\"params\":{s}}}\n", .{ method, params });
    defer gpa.free(line);
    try writeAll(io, stream, line);
    var lines: Lines = .{ .gpa = gpa };
    defer lines.deinit();
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = try readSome(io, stream, &buf, timeout);
        if (n == 0) return error.Closed;
        try lines.add(buf[0..n]);
        while (lines.next()) |l| if (std.mem.trim(u8, l, " \r").len > 0) return gpa.dupe(u8, l);
    }
}

pub fn request(gpa: Allocator, io: Io, path: []const u8, method: []const u8, params: []const u8) !void {
    const line = try exchange(gpa, io, path, method, params);
    defer gpa.free(line);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const answer = try json.parse(arena.allocator(), line);
    if (json.get(answer, "error")) |e| {
        std.log.warn("herdr: {s}: {s}", .{ method, json.str(e, "message") orelse "failed" });
        return error.Refused;
    }
}

pub fn snapshot(gpa: Allocator, io: Io, path: []const u8) !std.json.Parsed(Value) {
    const line = try exchange(gpa, io, path, "session.snapshot", "{}");
    defer gpa.free(line);
    var parsed = try std.json.parseFromSlice(Value, gpa, line, .{ .allocate = .alloc_always });
    errdefer parsed.deinit();
    parsed.value = json.get(json.get(parsed.value, "result"), "snapshot") orelse return error.NoSnapshot;
    return parsed;
}

const subscribe_line = blk: {
    var s: []const u8 = "{\"id\":\"core_sub\",\"method\":\"events.subscribe\",\"params\":{\"subscriptions\":[";
    const names = [_][]const u8{
        "workspace.created", "workspace.closed", "workspace.focused", "workspace.renamed",   "tab.created",
        "tab.closed",        "pane.created",     "pane.closed",       "pane.agent_detected", "pane.updated",
    };
    for (names, 0..) |n, i| s = s ++ (if (i > 0) "," else "") ++ "{\"type\":\"" ++ n ++ "\"}";
    break :blk s ++ "]}}\n";
};

/// Subscribes and hands every message to `handler.onMessage` until the
/// connection ends or herdr reports an error. The first is the confirmation.
pub fn listen(gpa: Allocator, io: Io, path: []const u8, handler: anytype) !void {
    const address = try Io.net.UnixAddress.init(path);
    const stream = try address.connect(io);
    defer stream.close(io);
    try writeAll(io, stream, subscribe_line);
    var lines: Lines = .{ .gpa = gpa };
    defer lines.deinit();
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = try readSome(io, stream, &buf, .none);
        if (n == 0) return;
        try lines.add(buf[0..n]);
        while (lines.next()) |l| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const msg = json.parse(arena.allocator(), l) catch continue;
            if (json.get(msg, "error")) |e| {
                std.log.warn("herdr: subscription: {s}", .{json.str(e, "message") orelse "failed"});
                return;
            }
            try handler.onMessage(json.str(msg, "event"), json.get(msg, "data"));
        }
    }
}
