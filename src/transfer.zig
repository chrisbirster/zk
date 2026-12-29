//! Offline transfers work even when the SQLite index is unavailable.
const std = @import("std");
const th = @import("thrawn");
const note = @import("note.zig");
const Io = std.Io;
const Dir = Io.Dir;
const mem = std.mem;
const path = std.fs.path;
const Text = []const u8;
const Allocator = mem.Allocator;
const Paths = std.ArrayList(Text);
const Sha256 = std.crypto.hash.sha2.Sha256;
const manifest = ".zk-backup.sha256";
const private_file: Dir.CreateFileOptions = .{ .permissions = .fromMode(0o600), .exclusive = true };
const private_dir: Dir.Permissions = .fromMode(0o700);
const no_follow: Dir.OpenOptions = .{ .iterate = true, .follow_symlinks = false };

fn within(child: Text, parent: Text) bool {
    return mem.startsWith(u8, child, parent) and
        (parent.len == 1 or child.len == parent.len or child[parent.len] == '/');
}

// Open one component at a time. O_NOFOLLOW on a multi-component path would
// protect only its last component. Check for overlapping roots before mkdir.
fn openTree(io: Io, base: Dir, name: Text, create: bool, source: ?Text) !Dir {
    const absolute = path.isAbsolute(name);
    var current = try base.openDir(io, if (absolute) "/" else ".", no_follow);
    errdefer current.close(io);
    var parts = mem.tokenizeScalar(u8, name, '/');
    var created = false;
    var first = absolute;
    while (parts.next()) |part| {
        if (mem.eql(u8, part, ".")) continue;
        if (created and mem.eql(u8, part, "..")) return error.InvalidDestination;
        // Standard macOS temporary directories live under /private.
        const system_alias = @import("builtin").os.tag == .macos and first and
            (mem.eql(u8, part, "tmp") or mem.eql(u8, part, "var"));
        first = false;
        const child = current.openDir(io, part, .{ .iterate = true, .follow_symlinks = system_alias }) catch |err| blk: {
            if (err != error.FileNotFound or !create) return err;
            if (!created) if (source) |src| {
                var buf: [Dir.max_path_bytes]u8 = undefined;
                if (within(buf[0..try current.realPath(io, &buf)], src)) return error.OverlappingDirectories;
            };
            try current.createDir(io, part, private_dir);
            created = true;
            break :blk try current.openDir(io, part, no_follow);
        };
        current.close(io);
        current = child;
    }
    if (source) |src| {
        var buf: [Dir.max_path_bytes]u8 = undefined;
        const dst = buf[0..try current.realPath(io, &buf)];
        if (within(dst, src) or within(src, dst)) return error.OverlappingDirectories;
    }
    return current;
}

fn parentDir(io: Io, root: Dir, relative: Text, create: bool) !Dir {
    return openTree(io, root, path.dirname(relative) orelse ".", create, null);
}

fn collect(a: Allocator, io: Io, root: Dir, markdown_only: bool) !Paths {
    var pending: Paths = .empty;
    var files: Paths = .empty;
    try pending.append(a, "");
    while (pending.pop()) |prefix| {
        const dir = try openTree(io, root, prefix, false, null);
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.name[0] == '.') continue;
            const kind = if (entry.kind == .unknown)
                (try dir.statFile(io, entry.name, .{ .follow_symlinks = false })).kind
            else
                entry.kind;
            switch (kind) {
                .directory => try pending.append(a, try path.join(a, &.{ prefix, entry.name })),
                .file => {
                    if (markdown_only and !std.ascii.endsWithIgnoreCase(entry.name, ".md")) continue;
                    try files.append(a, try path.join(a, &.{ prefix, entry.name }));
                },
                else => continue,
            }
        }
    }
    mem.sort(Text, files.items, {}, struct {
        fn less(_: void, x: Text, y: Text) bool {
            return mem.lessThan(u8, x, y);
        }
    }.less);
    return files;
}

fn regular(io: Io, dir: Dir, basename: Text) !Io.File {
    if ((try dir.statFile(io, basename, .{ .follow_symlinks = false })).kind != .file)
        return error.ExpectedRegularFile;
    const file = try dir.openFile(io, basename, .{ .follow_symlinks = false });
    errdefer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.ExpectedRegularFile;
    return file;
}

fn stageFile(io: Io, source: Dir, stage: Dir, relative: Text, checksum: bool) ![32]u8 {
    const from = try parentDir(io, source, relative, false);
    defer from.close(io);
    const to = try parentDir(io, stage, relative, true);
    defer to.close(io);
    const basename = path.basename(relative);
    const input = try regular(io, from, basename);
    defer input.close(io);
    const output = try to.createFile(io, basename, private_file);
    defer output.close(io);
    const before = try input.stat(io);
    var hasher = Sha256.init(.{});
    var buf: [64 * 1024]u8 = undefined;
    var offset: u64 = 0;
    while (offset < before.size) {
        const n = try input.readPositional(io, &.{&buf}, offset);
        if (n == 0) return error.SourceChanged;
        try output.writeStreamingAll(io, buf[0..n]);
        if (checksum) hasher.update(buf[0..n]);
        offset += n;
    }
    const after = try input.stat(io);
    if (offset != before.size or after.size != before.size or
        before.mtime.nanoseconds != after.mtime.nanoseconds) return error.SourceChanged;
    try output.sync(io);
    return hasher.finalResult();
}

fn checkIds(ctx: *th.Context, a: Allocator, io: Io, dest: Dir, stage: Dir, incoming: []const Text) !void {
    const existing = try collect(a, io, dest, true);
    var ids: std.array_hash_map.String(Text) = .empty;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    for ([_]Dir{ dest, stage }, [_][]const Text{ existing.items, incoming }) |dir, paths| {
        for (paths) |relative| {
            _ = scratch.reset(.retain_capacity);
            const tmp = scratch.allocator();
            const parent = try parentDir(io, dir, relative, false);
            defer parent.close(io);
            const file = try regular(io, parent, path.basename(relative));
            defer file.close(io);
            var reader = file.reader(io, &.{});
            const bytes = try reader.interface.allocRemaining(tmp, .limited(64 * 1024 * 1024));
            if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
            const parsed = try note.parse(tmp, relative, bytes);
            if (ids.get(parsed.id)) |conflict| {
                try ctx.printError("Duplicate ID {s} in {s} and {s}\n", .{ parsed.id, conflict, relative });
                return error.DuplicateNoteId;
            }
            try ids.put(a, try a.dupe(u8, parsed.id), relative);
        }
    }
}

// Check every input path before publishing any file. renamePreserve also
// refuses a collision introduced between this check and publication.
fn checkVacant(io: Io, dest: Dir, relative: Text) !void {
    const parent = parentDir(io, dest, relative, false) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer parent.close(io);
    _ = parent.statFile(io, path.basename(relative), .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    return error.PathAlreadyExists;
}

pub fn run(ctx: *th.Context, init: std.process.Init, vault: Text) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const action = ctx.command.name;
    const backup = mem.eql(u8, action, "backup");
    const restore = mem.eql(u8, action, "restore");
    const importing = mem.eql(u8, action, "import");
    const inbound = restore or importing;
    const dir = ctx.args[0];
    if (dir.len == 0) return error.ExpectedDirectory;
    const src = try openTree(io, .cwd(), if (inbound) dir else vault, false, null);
    defer src.close(io);
    const src_path = try src.realPathFileAlloc(io, ".", a);
    const dest = openTree(io, .cwd(), if (inbound) vault else dir, true, src_path) catch |err| {
        if (err == error.OverlappingDirectories)
            try ctx.printError("Keep the transfer directory and the vault outside each other.\n", .{});
        return err;
    };
    defer dest.close(io);
    if (!importing) {
        var it = dest.iterate();
        while (try it.next(io)) |entry| {
            if (restore and entry.name[0] == '.') continue;
            try ctx.printError("Choose a new or empty destination. Found {s}.\n", .{entry.name});
            return error.DestinationNotEmpty;
        }
    }

    const snapshot = backup or restore;
    var files = try collect(a, io, src, !snapshot);
    const count = files.items.len;
    if (importing) for (files.items) |relative| {
        checkVacant(io, dest, relative) catch |err| {
            try ctx.printError("Cannot import {s}. Check for conflicting paths.\n", .{relative});
            return err;
        };
    };

    // Stage on the destination filesystem. A failed validation never publishes
    // a partial import, and an interrupted backup cannot have a valid manifest.
    var random: [16]u8 = undefined;
    try io.randomSecure(&random);
    const temp = try std.fmt.allocPrint(a, ".zk-transfer-{x}", .{random});
    try dest.createDir(io, temp, private_dir);
    defer dest.deleteTree(io, temp) catch {};
    const stage = try dest.openDir(io, temp, no_follow);
    defer stage.close(io);
    var checks: std.ArrayList(u8) = .empty;
    if (snapshot) try checks.appendSlice(a, "zk-backup-v1\n");
    for (files.items) |relative| {
        const digest = try stageFile(io, src, stage, relative, snapshot);
        if (snapshot) {
            // NUL-delimited records support filenames containing newlines.
            try checks.print(a, "{x}  {s}\x00", .{ digest, relative });
        }
    }
    if (importing) try checkIds(ctx, a, io, dest, stage, files.items);
    if (restore) {
        // Only paths discovered in the directory are opened. The manifest
        // never supplies a pathname to a filesystem operation.
        const file = regular(io, src, manifest) catch |err| {
            try ctx.printError("Cannot read {s}. Use a backup created by zk backup.\n", .{manifest});
            return err;
        };
        defer file.close(io);
        const actual = try a.alloc(u8, checks.items.len);
        if ((try file.stat(io)).size != actual.len or
            try file.readPositionalAll(io, actual, 0) != actual.len or
            !mem.eql(u8, actual, checks.items))
        {
            try ctx.printError("Backup verification failed. Check for missing, changed or extra files.\n", .{});
            return error.BackupMismatch;
        }
    }
    if (backup) {
        const file = try stage.createFile(io, manifest, private_file);
        defer file.close(io);
        try file.writeStreamingAll(io, checks.items);
        try file.sync(io);
        try files.append(a, manifest);
    }
    for (files.items) |relative| {
        const parent = try parentDir(io, stage, relative, false);
        defer parent.close(io);
        const target = try parentDir(io, dest, relative, true);
        defer target.close(io);
        const basename = path.basename(relative);
        try parent.renamePreserve(basename, target, basename, io);
    }
    try ctx.print("{s} complete, {d} files copied.\n", .{ action, count });
}

test "transfer roots compare whole path components including same, parent and root" {
    const expect = std.testing.expect;
    try expect(within("/vault", "/vault"));
    try expect(within("/vault/sub/note.md", "/vault"));
    try expect(within("/vault", "/"));
    try expect(!within("/vault-copy", "/vault"));
    try expect(!within("/vault", "/vault/sub"));
}

test "collection sorts relative paths for reproducible manifests and skips hidden trees" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try tmp.dir.createDirPath(io, "nested/.cache");
    for ([_]Text{ "z.md", "nested/.cache/secret.md", "nested/m.MD", "a.bin", "nested/.draft.md" }) |name|
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "x" });
    try tmp.dir.symLink(io, "nested", "shortcut", .{ .is_directory = true });
    const all = try collect(arena.allocator(), io, tmp.dir, false);
    try std.testing.expectEqual(3, all.items.len);
    for (all.items, [_]Text{ "a.bin", "nested/m.MD", "z.md" }) |actual, expected|
        try std.testing.expectEqualStrings(expected, actual);
    const notes = try collect(arena.allocator(), io, tmp.dir, true);
    try std.testing.expectEqual(2, notes.items.len);
    for (notes.items, all.items[1..]) |actual, expected|
        try std.testing.expectEqualStrings(expected, actual);
}

test "staging preserves bytes and hashes across buffer boundaries without clobbering" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const stage = try tmp.dir.createDirPathOpen(io, ".stage", .{});
    defer stage.close(io);
    const name = "part\n2.bin";
    const bytes = try std.testing.allocator.alloc(u8, 2 * 65536 + 1);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, i| byte.* = @intCast(i % 251);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = bytes });
    var expected: [32]u8 = undefined;
    Sha256.hash(bytes, &expected, .{});
    const digest = try stageFile(io, tmp.dir, stage, name, true);
    try std.testing.expectEqualSlices(u8, &expected, &digest);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "changed" });
    try std.testing.expectError(error.PathAlreadyExists, stageFile(io, tmp.dir, stage, name, true));
    const copy = try stage.readFileAlloc(io, name, std.testing.allocator, .limited(bytes.len + 1));
    defer std.testing.allocator.free(copy);
    try std.testing.expectEqualSlices(u8, bytes, copy);
    try std.testing.expectEqual(0o600, (try stage.statFile(io, name, .{})).permissions.toMode() & 0o777);
}

test "import preflight treats dangling links and directories as occupied destinations" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.symLink(io, "absent", "dangling.md", .{});
    try tmp.dir.createDir(io, "folder.md", private_dir);
    try std.testing.expectError(error.PathAlreadyExists, checkVacant(io, tmp.dir, "dangling.md"));
    try std.testing.expectError(error.PathAlreadyExists, checkVacant(io, tmp.dir, "folder.md"));
    try checkVacant(io, tmp.dir, "new/file.md");
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "new", .{}));
}
