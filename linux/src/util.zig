//! Small GObject helpers.
const std = @import("std");

pub extern fn g_object_new(usize, ?[*:0]const u8, ...) *anyopaque;
pub extern fn g_object_ref_sink(*anyopaque) *anyopaque;
extern fn g_object_ref(*anyopaque) *anyopaque;
extern fn g_object_unref(*anyopaque) void;
extern fn g_type_name_from_instance(*anyopaque) [*:0]const u8;
extern fn g_signal_connect_data(*anyopaque, [*:0]const u8, *const anyopaque, ?*anyopaque, ?*const anyopaque, c_int) c_ulong;
extern fn g_signal_handlers_disconnect_matched(*anyopaque, c_int, c_uint, u32, ?*anyopaque, ?*const anyopaque, ?*anyopaque) c_uint;

pub fn signal(object: anytype, name: [:0]const u8, callback: *const anyopaque, data: ?*anyopaque) void {
    _ = g_signal_connect_data(@ptrCast(object), name, callback, data, null, 0);
}
/// Removes the handlers that were connected with `data`.
pub fn disconnect(object: anytype, data: *anyopaque) c_uint {
    return g_signal_handlers_disconnect_matched(@ptrCast(object), 16, 0, 0, null, null, data);
}
pub fn ref(object: anytype) @TypeOf(object) {
    return @ptrCast(@alignCast(g_object_ref(@ptrCast(object))));
}
pub fn unref(object: anytype) void {
    g_object_unref(@ptrCast(object));
}
pub fn typeName(object: anytype) []const u8 {
    return std.mem.span(g_type_name_from_instance(@ptrCast(object)));
}
