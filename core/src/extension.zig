//! Installs spaceherd's own VS Code extension into the local VS Code server,
//! which lists user extensions in <server data dir>/extensions/extensions.json
//! and ignores folders that aren't there.
const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const Value = json.Value;
const config = @import("config.zig");

const manifest = @embedFile("extension-package.json");
const script = @embedFile("extension.js");

pub fn install(a: Allocator, io: Io, data_dir: []const u8) !void {
    const cwd: Io.Dir = .cwd();
    const m = try json.parse(a, manifest);
    const version = json.str(m, "version").?;
    const id = try std.fmt.allocPrint(a, "{s}.{s}", .{ json.str(m, "publisher").?, json.str(m, "name").? });
    const folder = try std.fmt.allocPrint(a, "{s}-{s}", .{ id, version });
    const extensions = try std.fs.path.join(a, &.{ data_dir, "extensions" });
    const dir = try std.fs.path.join(a, &.{ extensions, folder });
    try cwd.createDirPath(io, dir);
    for ([_][]const u8{ "package.json", "extension.js" }, [_][]const u8{ manifest, script }) |name, data| {
        const path = try std.fs.path.join(a, &.{ dir, name });
        const old = cwd.readFileAlloc(io, path, a, .limited(1 << 20)) catch "";
        if (!mem.eql(u8, old, data)) try cwd.writeFile(io, .{ .sub_path = path, .data = data });
    }

    const list_path = try std.fs.path.join(a, &.{ extensions, "extensions.json" });
    const list: []const Value = blk: {
        const text = cwd.readFileAlloc(io, list_path, a, .limited(16 << 20)) catch |err| switch (err) {
            error.FileNotFound => break :blk &.{},
            else => return err,
        };
        const v = json.parse(a, text) catch break :blk &.{};
        break :blk if (v == .array) v.array.items else &.{};
    };
    var out: std.json.Array = .init(a);
    for (list) |e| {
        const mine = std.ascii.eqlIgnoreCase(json.str(json.get(e, "identifier"), "id") orelse "", id);
        const at = json.str(e, "relativeLocation") orelse "";
        if (!mine) {
            try out.append(e);
        } else if (mem.eql(u8, at, folder) and mem.eql(u8, json.str(e, "version") orelse "", version)) {
            return;
        } else if (at.len > 0 and !mem.eql(u8, at, folder) and mem.startsWith(u8, at, id) and mem.indexOfScalar(u8, at, '/') == null) {
            // An older version of ours.
            try cwd.deleteTree(io, try std.fs.path.join(a, &.{ extensions, at }));
        }
    }
    const entry = try json.write(a, .{
        .identifier = .{ .id = id },
        .version = version,
        .location = .{ .@"$mid" = 1, .path = dir, .scheme = "file" },
        .relativeLocation = folder,
        .metadata = .{ .installedTimestamp = Io.Clock.real.now(io).toMilliseconds(), .source = "vsix", .pinned = true },
    });
    try out.append(try json.parse(a, entry));
    try config.writeAtomic(a, io, list_path, try json.write(a, Value{ .array = out }), 0o644);
}
