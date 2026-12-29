//! Explicit, local Git history. Never discover a repository in a parent folder
//! or commit the SQLite index, attachments or unrelated staged paths.
const std = @import("std");
const th = @import("thrawn");
const Init = std.process.Init;
const Text = []const u8;
const Action = enum { init, status, commit, log };

const markdown = &[_]Text{
    ":(glob,icase)**/*.md",
    ":(exclude,glob)**/.*",
    ":(exclude,glob)**/.*/**",
};

fn git(init: Init, vault: Text, args: []const Text, limit_paths: bool) !void {
    const a = init.arena.allocator();
    var argv: std.ArrayList(Text) = .empty;
    try argv.appendSlice(a, &.{ "git", "--no-pager", "-C", vault });
    if (limit_paths) try argv.appendSlice(a, &.{ "--git-dir=.git", "--work-tree=." });
    try argv.appendSlice(a, args);
    if (limit_paths) {
        try argv.append(a, "--");
        try argv.appendSlice(a, markdown);
    }
    var child = try std.process.spawn(init.io, .{ .argv = argv.items });
    defer child.kill(init.io);
    if (!(try child.wait(init.io)).success()) return error.GitFailed;
}

pub fn run(ctx: *th.Context, init: Init, vault: Text) !void {
    const action = std.meta.stringToEnum(Action, ctx.args[0]) orelse return error.ExpectedInitStatusCommitOrLog;
    const message = ctx.optionValue("message");
    if (action != .commit and message != null) return error.MessageRequiresCommit;
    for ([_]Text{ "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS" }) |key| {
        if (init.environ_map.get(key) != null) return error.UnsafeGitEnvironment;
    }
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    if (action == .init) _ = try cwd.createDirPathStatus(io, vault, .fromMode(0o700));
    const dir = try cwd.openDir(io, vault, .{});
    defer dir.close(io);
    const metadata = dir.openDir(io, ".git", .{ .follow_symlinks = false }) catch |err| {
        if (err != error.FileNotFound) return err;
        if (action != .init) {
            try ctx.printError("Run zk git init in this vault first.\n", .{});
            return error.MissingVaultRepository;
        }
        try git(init, vault, &.{ "init", "-b", "main" }, false);
        const repo = try dir.openDir(io, ".git", .{ .follow_symlinks = false });
        defer repo.close(io);
        repo.createDir(io, "info", .fromMode(0o700)) catch |e| if (e != error.PathAlreadyExists) return e;
        const info = try repo.openDir(io, "info", .{ .follow_symlinks = false });
        defer info.close(io);
        const file = info.openFile(io, "exclude", .{ .mode = .write_only, .allow_directory = false, .follow_symlinks = false }) catch |e| switch (e) {
            error.FileNotFound => try info.createFile(io, "exclude", .{ .exclusive = true, .permissions = .fromMode(0o600) }),
            else => return e,
        };
        defer file.close(io);
        var writer = file.writer(io, &.{});
        try writer.seekTo(try file.length(io));
        try writer.interface.writeAll("\n/.zk/\n");
        try writer.interface.flush();
        return;
    };
    defer metadata.close(io);
    try metadata.access(io, "HEAD", .{ .read = true });
    switch (action) {
        .init => try ctx.print("Vault repository already exists.\n", .{}),
        .status => try git(init, vault, &.{ "status", "--short", "--untracked-files=all" }, true),
        .log => try git(init, vault, &.{ "log", "--oneline", "-n", "20" }, true),
        .commit => {
            const msg = message orelse "Update Markdown notes";
            if (std.mem.trim(u8, msg, " \n\t\r").len == 0) return error.EmptyCommitMessage;
            try git(init, vault, &.{ "add", "-A" }, true);
            try git(init, vault, &.{ "commit", "--only", "-m", msg }, true);
        },
    }
}
