//! Spaceherd's shared core: everything the macOS and Linux apps have in common.
pub const json = @import("json.zig");
pub const text = @import("text.zig");
pub const scripts = @import("scripts.zig");
pub const config = @import("config.zig");
pub const core = @import("core.zig");
pub const Core = core.Core;
pub const Machine = core.Machine;
pub const updates = @import("updates.zig");
pub const Runtime = @import("runtime.zig").Runtime;
