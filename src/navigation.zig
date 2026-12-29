//! Resolve IDs through the index, but show, edit and link the Markdown itself.
const std = @import("std");
const th = @import("thrawn");
const Db = @import("sqlite.zig").Db;
const markdown = @import("note.zig");
const Io = std.Io;
const Text = []const u8;
const eql = std.mem.eql;
const max_note_size = 64 * 1024 * 1024;

// An orphan has no connection to a different existing note. A self-reference
// or a broken outgoing link alone doesn't make it discoverable.
pub const orphan_filter =
    \\FROM notes n
    \\WHERE NOT EXISTS (SELECT 1 FROM links l JOIN notes t ON t.id=l.target
    \\                  WHERE l.note=n.rowid AND t.id<>n.id)
    \\  AND NOT EXISTS (SELECT 1 FROM links l WHERE l.target=n.id AND l.note<>n.rowid)
;

const outgoing =
    \\SELECT coalesce(t.title,'[missing]'),l.target,t.path,t.date
    \\FROM notes n JOIN links l ON n.rowid=l.note LEFT JOIN notes t ON t.id=l.target
    \\WHERE n.id=? ORDER BY t.title,l.target
;
const incoming =
    \\SELECT n.title,n.id,n.path,n.date
    \\FROM notes n JOIN links l ON n.rowid=l.note
    \\WHERE l.target=? ORDER BY n.date DESC,n.path
;
const Action = enum { open, show, link, links, backlinks, orphans, broken, random };

pub fn run(ctx: *th.Context, init: std.process.Init, db: Db, vault: Text) !void {
    const action = std.meta.stringToEnum(Action, ctx.command.name) orelse return error.UnknownAction;
    const a = init.arena.allocator();
    switch (action) {
        .random => try list(ctx, db, "SELECT title,id,path,date FROM notes ORDER BY random() LIMIT 1", null),
        .orphans => try list(ctx, db, "SELECT n.title,n.id,n.path,n.date " ++ orphan_filter ++ " ORDER BY n.path", null),
        .broken => try broken(ctx, db),
        // Backlinks also help find references to a deleted ID.
        .backlinks => try list(ctx, db, incoming, ctx.args[0]),
        .links => {
            _ = try lookup(ctx, db, a, ctx.args[0]);
            try list(ctx, db, outgoing, ctx.args[0]);
        },
        .open, .show, .link => {
            const source = try lookup(ctx, db, a, ctx.args[0]);
            const io = init.io;
            const parent = try openParent(io, vault, source.path);
            defer parent.close(io);
            const basename = std.fs.path.basename(source.path);
            const file = try parent.openFile(io, basename, .{
                .mode = if (action == .link) .read_write else .read_only,
                .lock = if (action == .link) .exclusive else .none,
                .follow_symlinks = false,
                .allow_directory = false,
            });
            defer file.close(io);
            const stat = try file.stat(io);
            if (stat.kind != .file or stat.size >= max_note_size) return error.InvalidNoteFile;
            if (action != .show and stat.nlink != 1) return error.HardLinkedNote;
            if (action == .open) return @import("new.zig").edit(init, try std.fs.path.join(a, &.{ vault, source.path }));

            const raw = try a.alloc(u8, @intCast(stat.size));
            if (try file.readPositionalAll(io, raw, 0) != raw.len or
                std.hash.Wyhash.hash(0, raw) != source.fingerprint) return error.NoteChanged;
            if (action == .show) return ctx.stdout.writeAll(raw);

            const target = try lookup(ctx, db, a, ctx.args[1]);
            const contents = try linked(a, source.path, raw, target.id, target.title) orelse {
                try ctx.print("Already linked {s} to {s}\n", .{ source.id, target.id });
                return;
            };
            try replace(io, parent, basename, stat, contents);
            try ctx.print("Linked {s} to {s}\n", .{ source.id, target.id });
        },
    }
}

fn list(ctx: *th.Context, db: Db, sql: Text, id: ?Text) !void {
    const q = try db.prepare(sql);
    defer q.close();
    if (id) |value| try q.bind(1, value);
    while (try q.next()) {
        const row = .{ .title = q.text(0), .id = q.text(1), .path = q.text(2), .date = q.text(3) };
        if (ctx.hasOption("json")) {
            try ctx.print("{f}\n", .{std.json.fmt(row, .{})});
        } else {
            try ctx.print("{s}\t{s}\t{s}\t{s}\n", .{ row.title, row.id, row.path, row.date });
        }
    }
}

fn broken(ctx: *th.Context, db: Db) !void {
    const q = try db.prepare(
        \\SELECT n.path,n.id,l.target FROM links l JOIN notes n ON n.rowid=l.note
        \\WHERE NOT EXISTS (SELECT 1 FROM notes t WHERE t.id=l.target)
        \\ORDER BY n.path,l.target
    );
    defer q.close();
    while (try q.next()) {
        const row = .{ .path = q.text(0), .id = q.text(1), .target = q.text(2) };
        if (ctx.hasOption("json")) {
            try ctx.print("{f}\n", .{std.json.fmt(row, .{})});
        } else {
            try ctx.print("{s}\t{s}\t{s}\n", .{ row.path, row.id, row.target });
        }
    }
}

const Entry = struct { id: Text, path: Text, title: Text, fingerprint: u64 };

fn lookup(ctx: *th.Context, db: Db, a: std.mem.Allocator, id: Text) !Entry {
    const q = try db.prepare("SELECT path,title,fingerprint FROM notes WHERE id=?");
    defer q.close();
    try q.bind(1, id);
    if (!try q.next()) {
        try ctx.printError("No note with ID {s}\n", .{id});
        return error.NoteNotFound;
    }
    return .{
        .id = id,
        .path = try a.dupe(u8, q.text(0)),
        .title = try a.dupe(u8, q.text(1)),
        .fingerprint = @bitCast(q.int(2)),
    };
}

// Never use the user-supplied ID as a file path. Check each directory in the
// indexed path independently in case it was replaced by a symlink after sync.
fn openParent(io: Io, vault: Text, path: Text) !Io.Dir {
    if (!std.ascii.endsWithIgnoreCase(path, ".md") or std.mem.findScalar(u8, path, 0) != null)
        return error.InvalidNotePath;
    var dir = try Io.Dir.cwd().openDir(io, vault, .{});
    errdefer dir.close(io);
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or part[0] == '.') return error.InvalidNotePath;
        if (parts.peek() == null) return dir;
        const next = try dir.openDir(io, part, .{ .follow_symlinks = false });
        dir.close(io);
        dir = next;
    }
    return error.InvalidNotePath;
}

// The same parser used for indexing verifies the new edge before any write.
// In particular, never append an invisible link inside an unclosed code fence.
fn linked(a: std.mem.Allocator, path: Text, raw: Text, id: Text, title: Text) !?Text {
    if (id.len == 0 or std.mem.trim(u8, id, " \t").len != id.len or
        std.mem.findAny(u8, id, "[]|\r\n") != null) return error.InvalidLinkId;
    const before = try markdown.parse(a, path, raw);
    if (eql(u8, id, before.id)) return error.SelfLink;
    for (before.links) |target| if (eql(u8, id, target)) return null;

    const eol: Text = if (std.mem.find(u8, raw, "\r\n") != null) "\r\n" else "\n";
    const label = !eql(u8, title, id) and std.mem.findAny(u8, title, "[]|\r\n") == null;
    const prefix: Text = if (raw.len == 0 or raw[raw.len - 1] == '\n') "" else eol;
    const result = try std.mem.concat(a, u8, &.{
        raw, prefix, "[[", id, if (label) "|" else "", if (label) title else "", "]]", eol,
    });
    if (result.len >= max_note_size) return error.NoteTooLarge;
    const after = try markdown.parse(a, path, result);
    for (after.links) |target| if (eql(u8, id, target)) return result;
    return error.UnclosedCodeFence;
}

fn replace(io: Io, parent: Io.Dir, name: Text, stat: Io.File.Stat, bytes: Text) !void {
    if (stat.permissions.readOnly()) return error.ReadOnlyNote;
    var temp = try parent.createFileAtomic(io, name, .{ .permissions = .fromMode(0o600), .replace = true });
    defer temp.deinit(io);
    try temp.file.writePositionalAll(io, bytes, 0);
    try temp.file.setPermissions(io, .fromMode(stat.permissions.toMode() & 0o777));
    try temp.file.sync(io);
    const now = try parent.statFile(io, name, .{ .follow_symlinks = false });
    if (now.inode != stat.inode or now.size != stat.size or
        now.ctime.compare(.neq, stat.ctime) or now.mtime.compare(.neq, stat.mtime))
        return error.NoteChanged;
    try temp.replace(io);
}

test "link creation preserves line endings and skips invalid destinations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("line\r\ntext\r\n[[id|Target]]\r\n", (try linked(a, "one.md", "line\r\ntext", "id", "Target")).?);
    try std.testing.expectEqualStrings("[[id]]\n", (try linked(a, "one.md", "", "id", "Bad]] label")).?);
    try std.testing.expect(try linked(a, "one.md", "[[id|old alias]]", "id", "New") == null);
    try std.testing.expectError(error.InvalidLinkId, linked(a, "one.md", "", "id|fake", "New"));
    try std.testing.expectError(error.UnclosedCodeFence, linked(a, "one.md", "~~~\n", "id", "New"));
}

test "example markup does not suppress a real link and a second insertion is idempotent" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = "---\nid: source\n---\n`[[id]]`\n\\[[id]]\n~~~\n[[id]]\n~~~\n";
    const result = (try linked(a, "note.md", raw, "id", "同じ")).?;
    try std.testing.expectEqualStrings(raw ++ "[[id|同じ]]\n", result);
    try std.testing.expect(try linked(a, "note.md", result, "id", "Renamed") == null);
    try std.testing.expectError(error.SelfLink, linked(a, "note.md", raw, "source", "Same note"));
}

test "wiki link IDs must survive Markdown parsing exactly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Text{ "", " id", "id\t", "id|alias", "id[", "id]", "id\rline", "id\nline" }) |id|
        try std.testing.expectError(error.InvalidLinkId, linked(a, "note.md", "", id, "Alias"));
    const fallback = (try linked(a, "note.md", "", "sub/note 2.md", "Title\n[[extra]]")).?;
    try std.testing.expectEqualStrings("[[sub/note 2.md]]\n", fallback);
}

test "opening an indexed path refuses absolute, hidden and parent components" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "sub/.hidden");
    const vault = try tmp.dir.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(vault);
    for ([_]Text{ "/escape.md", "../sibling.md", "sub/../flat.md", "sub/.hidden/item.md", "sub//item.md", "bad\x00.md", "sub/data.txt" }) |bad|
        try std.testing.expectError(error.InvalidNotePath, openParent(io, vault, bad));
    const parent = try openParent(io, vault, "sub/valid.MD");
    defer parent.close(io);
    try std.testing.expectEqual((try tmp.dir.statFile(io, "sub", .{})).inode, (try parent.stat(io)).inode);
}

test "a concurrently replaced note is preserved even when its size is unchanged" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "note.md", .data = "first" });
    const before = try tmp.dir.statFile(io, "note.md", .{});
    try tmp.dir.writeFile(io, .{ .sub_path = "edit", .data = "later" });
    try tmp.dir.rename("edit", tmp.dir, "note.md", io);
    try std.testing.expectError(error.NoteChanged, replace(io, tmp.dir, "note.md", before, "first\n[[target]]\n"));
    const data = try tmp.dir.readFileAlloc(io, "note.md", std.testing.allocator, .limited(128));
    defer std.testing.allocator.free(data);
    try std.testing.expectEqualStrings("later", data);
    var entries = tmp.dir.iterate();
    try std.testing.expectEqualStrings("note.md", (try entries.next(io)).?.name);
    try std.testing.expect(try entries.next(io) == null);
}
