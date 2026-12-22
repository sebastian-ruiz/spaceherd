//! Small helpers for reading and writing JSON values.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Value = std.json.Value;

pub fn get(v: ?Value, key: []const u8) ?Value {
    const val = v orelse return null;
    if (val != .object) return null;
    const x = val.object.get(key) orelse return null;
    return if (x == .null) null else x;
}

pub fn str(v: ?Value, key: []const u8) ?[]const u8 {
    const x = get(v, key) orelse return null;
    return if (x == .string) x.string else null;
}

pub fn int(v: ?Value, key: []const u8) ?i64 {
    const x = get(v, key) orelse return null;
    return switch (x) {
        .integer => |i| i,
        .float => |f| if (@abs(f) < 1e15) @trunc(f) else null,
        else => null,
    };
}

pub fn boolean(v: ?Value, key: []const u8) bool {
    const x = get(v, key) orelse return false;
    return x == .bool and x.bool;
}

pub fn items(v: ?Value, key: []const u8) []const Value {
    const x = get(v, key) orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}

pub fn parse(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{ .allocate = .alloc_always });
}

pub fn write(gpa: Allocator, v: anytype) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, v, .{ .emit_null_optional_fields = false });
}

/// As JSON.stringify(v, null, 2).
pub fn writePretty(gpa: Allocator, v: Value) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, v, .{ .whitespace = .indent_2 });
}

/// The values of a JSON array that are strings.
pub fn strings(arena: Allocator, v: ?Value, key: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (items(v, key)) |x| if (x == .string) try out.append(arena, x.string);
    return out.items;
}
