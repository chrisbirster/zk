const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const thrawn = b.dependency("thrawn", .{ .target = target, .optimize = optimize });
    const sqlite = b.dependency("sqlite", .{});
    const zk = b.addModule("zk", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    zk.addImport("thrawn", thrawn.module("thrawn"));
    zk.addCSourceFile(.{
        .file = sqlite.path("sqlite3.c"),
        .flags = &.{ "-DSQLITE_ENABLE_FTS5", "-DSQLITE_OMIT_LOAD_EXTENSION", "-DSQLITE_DQS=0", "-DSQLITE_DEFAULT_FILE_PERMISSIONS=0600" },
    });

    const exe = b.addExecutable(.{
        .name = "zk",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zk", .module = zk }},
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run zk").dependOn(&run.step);

    const tests = b.addRunArtifact(b.addTest(.{ .root_module = zk }));
    const test_step = b.step("test", "Run unit and isolated CLI tests");
    const unit_step = b.step("test-unit", "Run Zig and SQLite tests");
    const integration_step = b.step("test-integration", "Run isolated CLI and embedded host tests");
    unit_step.dependOn(&tests.step);
    test_step.dependOn(unit_step);
    test_step.dependOn(integration_step);
    // The release script uses the same list to check optimized binaries.
    var suites = std.mem.tokenizeAny(u8, @embedFile("tests/standalone.txt"), "\r\n");
    while (suites.next()) |suite| {
        const check = b.addSystemCommand(&.{"sh"});
        check.step.name = b.fmt("integration {s}", .{suite});
        check.addFileArg(b.path(b.fmt("tests/{s}.sh", .{suite})));
        check.addArtifactArg(exe);
        integration_step.dependOn(&check.step);
    }

    const toolbox = b.addExecutable(.{
        .name = "cb",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/toolbox.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zk", .module = zk }},
        }),
    });
    const demo = b.addRunArtifact(toolbox);
    demo.addPassthruArgs();
    b.step("toolbox", "Run an example Thrawn host with a zk branch").dependOn(&demo.step);
    const check = b.addSystemCommand(&.{"sh"});
    check.step.name = "integration toolbox";
    check.addFileArg(b.path("tests/toolbox.sh"));
    check.addArtifactArg(toolbox);
    integration_step.dependOn(&check.step);
}
