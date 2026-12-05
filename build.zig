const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency_options = .{ .target = target, .optimize = optimize };

    const options = b.addOptions();
    options.addOption([]const u8, "version", b.option([]const u8, "version", "Version printed by --version") orelse @import("build.zig.zon").version);
    const app = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "xml", .module = b.dependency("xml", dependency_options).module("xml") },
            .{ .name = "chasen", .module = b.dependency("chasen", dependency_options).module("chasen") },
            .{ .name = "options", .module = options.createModule() },
        },
    });
    const macos_sdk = b.option([]const u8, "macos-sdk", "Apple SDK used when cross-compiling for macOS");
    if (target.result.os.tag == .macos) {
        if (macos_sdk) |sdk| {
            app.addSystemFrameworkPath(b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "System/Library/Frameworks" })));
            app.addLibraryPath(b.graph.cwdRelativePath(b.pathJoin(&.{ sdk, "usr/lib" })));
        }
    }

    const exe = b.addExecutable(.{ .name = "bgg-tui", .root_module = app, .use_llvm = true });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Open the BoardGameGeek browser").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = app, .use_llvm = true });
    b.step("test", "Run offline tests").dependOn(&b.addRunArtifact(tests).step);
    const live = b.addExecutable(.{
        .name = "check-live-api",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/live.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "xml", .module = b.dependency("xml", dependency_options).module("xml") }},
        }),
        .use_llvm = true,
    });
    b.step("check-live-api", "Check BoardGameGeek with an explicit API token").dependOn(&b.addRunArtifact(live).step);
}
