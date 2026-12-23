const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const core = b.addModule("core", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .link_libc = true });
    addFiles(b, core);

    const cli = b.addExecutable(.{ .name = "core-testcli", .root_module = b.createModule(.{
        .root_source_file = b.path("src/testcli.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "core", .module = core }},
    }) });
    b.step("testcli", "Build the program test/compare.js runs").dependOn(&b.addInstallArtifact(cli, .{}).step);

    // For the macOS app, and test/live.c, which runs the core through it.
    const lib = b.addLibrary(.{ .name = "spaceherd", .linkage = .static, .root_module = b.createModule(.{
        .root_source_file = b.path("src/capi.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });
    addFiles(b, lib.root_module);
    // Ghostty's library has it already, and one program can hold it only once.
    lib.bundle_compiler_rt = b.option(bool, "compiler-rt", "Include Zig's runtime functions in the library (default: yes)") orelse true;
    b.installArtifact(lib);
    b.installFile("include/spaceherd.h", "include/spaceherd.h");

    const live = b.addExecutable(.{ .name = "core-live", .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }) });
    live.root_module.addCSourceFile(.{ .file = b.path("test/live.c"), .flags = &.{ "-Wall", "-Wextra" } });
    live.root_module.addIncludePath(b.path("include"));
    live.root_module.linkLibrary(lib);
    b.step("live", "Build the program test/live.js runs").dependOn(&b.addInstallArtifact(live, .{}).step);

    // Needs node, and herdr for the last one.
    const tests = b.step("test", "Compare the core with the JavaScript, and run it against herdr");
    for ([_][]const u8{ "compare", "settings", "sessions", "updates", "live" }) |name| {
        const run = b.addSystemCommand(&.{ "node", b.fmt("test/{s}.js", .{name}) });
        run.setCwd(b.path("."));
        run.has_side_effects = true;
        run.step.dependOn(&b.addInstallArtifact(cli, .{}).step);
        run.step.dependOn(&b.addInstallArtifact(live, .{}).step);
        tests.dependOn(&run.step);
    }
}

/// Files the Electron app also uses, until it's replaced.
fn addFiles(b: *std.Build, module: *std.Build.Module) void {
    module.addAnonymousImport("spaceherd-cli.sh", .{ .root_source_file = b.path("../src/main/spaceherd-cli.sh") });
    module.addAnonymousImport("extension-package.json", .{ .root_source_file = b.path("../src/vscode-extension/package.json") });
    module.addAnonymousImport("extension.js", .{ .root_source_file = b.path("../src/vscode-extension/extension.js") });
}
