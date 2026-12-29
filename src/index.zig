const std = @import("std");
const th = @import("thrawn");
const Db = @import("sqlite.zig").Db;
const note = @import("note.zig");
const Text = []const u8;

fn schema(db: Db, allow_create: bool) !void {
    const id = try db.scalar("PRAGMA application_id");
    if (id == 0 and allow_create and try db.scalar("SELECT COUNT(*) FROM sqlite_schema") == 0) {
        return db.exec(@embedFile("schema.sql"));
    }
    if (id != 1514877745) return error.UnrecognizedIndex;
    const version = try db.scalar("PRAGMA user_version");
    if (version == 1) {
        // Only sync can migrate. It holds a transaction and reparses Markdown,
        // including any preexisting type fields that v1 did not index.
        if (allow_create) {
            try db.exec("ALTER TABLE notes ADD COLUMN kind TEXT NOT NULL DEFAULT ''; PRAGMA user_version=2;");
            try clearIndex(db);
        }
    } else if (version != 2) return error.UnsupportedIndexVersion;
}

fn clearIndex(db: Db) !void {
    // A trigger and cascades cover normal deletion. A damaged index may
    // contain rows without a parent, so explicitly clear every derived table.
    try db.exec("DELETE FROM notes; DELETE FROM docs; DELETE FROM links; DELETE FROM headings; DELETE FROM tags; DELETE FROM tasks;");
}

pub fn check(db: Db) !void {
    try schema(db, false);
    const q = try db.prepare("PRAGMA quick_check");
    defer q.close();
    if (!try q.next() or !std.mem.eql(u8, q.text(0), "ok")) return error.IndexCorrupt;
    // Equal counts alone cannot detect an FTS row pointing at the wrong note.
    if (try db.scalar(
        \\SELECT (SELECT count(*) FROM docs) <> (SELECT count(*) FROM notes)
        \\    OR EXISTS(SELECT 1 FROM notes n LEFT JOIN docs d ON d.rowid=n.rowid WHERE d.title IS NOT n.title)
        \\    OR EXISTS(SELECT 1 FROM pragma_foreign_key_check)
    ) != 0) return error.InconsistentIndex;
}

fn unchanged(db: Db, path: Text, fingerprint: i64) !bool {
    const q = try db.prepare("SELECT fingerprint FROM notes WHERE path=?");
    defer q.close();
    try q.bind(1, path);
    return try q.next() and q.int(0) == fingerprint;
}

fn put(db: Db, path: Text, fingerprint: i64, n: note.Note) !void {
    try db.run("DELETE FROM notes WHERE path=?", .{path});
    try db.run("INSERT INTO notes(path,id,title,date,fingerprint,kind) VALUES (?,?,?,?,?,?)", .{ path, n.id, n.title, n.date, fingerprint, n.kind });
    const row = try db.scalar("SELECT last_insert_rowid()");
    try db.run("INSERT INTO docs(rowid,title,body) VALUES (?,?,?)", .{ row, n.title, n.body });
    for (n.tags) |tag| try db.run("INSERT INTO tags VALUES (?,?)", .{ row, tag });
    for (n.headings) |title| try db.run("INSERT INTO headings VALUES (?,?)", .{ row, title });
    for (n.links) |id| try db.run("INSERT INTO links VALUES (?,?)", .{ row, id });
    for (n.tasks) |task| try db.run("INSERT INTO tasks VALUES (?,?,?,?)", .{ row, task.line, @intFromBool(task.done), task.text });
}

pub fn sync(ctx: *th.Context, db: Db, io: std.Io, vault: Text, rebuild: bool) !usize {
    var dir = try std.Io.Dir.cwd().openDir(io, vault, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walkSelectively(ctx.allocator);
    defer {
        while (walker.stack.items.len > 0) walker.leave(io);
        walker.deinit();
    }
    try db.exec("PRAGMA foreign_keys=ON; BEGIN IMMEDIATE;");
    errdefer db.exec("ROLLBACK") catch {};
    try schema(db, true);
    if (rebuild) try clearIndex(db);
    try db.exec("CREATE TEMP TABLE seen(path TEXT PRIMARY KEY)");
    var updated: usize = 0;
    // Read through every file, including edits that preserve both size and mtime.
    // Only changed content needs to be parsed and written to the FTS index.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.basename[0] == '.') continue;
        if (entry.kind == .directory) {
            try walker.enter(io, entry);
            continue;
        }
        if (entry.kind != .file or !std.ascii.endsWithIgnoreCase(entry.basename, ".md")) continue;
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const raw = entry.dir.readFileAlloc(io, entry.basename, a, .limited(64 * 1024 * 1024)) catch |err| {
            try ctx.printError("Cannot read {s}\n", .{entry.path});
            return err;
        };
        try db.run("INSERT INTO seen VALUES (?)", .{entry.path});
        const fingerprint: i64 = @bitCast(std.hash.Wyhash.hash(0, raw));
        if (try unchanged(db, entry.path, fingerprint)) continue;
        if (!std.unicode.utf8ValidateSlice(raw)) {
            try ctx.printError("Expected UTF-8 in {s}\n", .{entry.path});
            return error.InvalidUtf8;
        }
        try put(db, entry.path, fingerprint, try note.parse(a, entry.path, raw));
        updated += 1;
    }
    try db.exec("DELETE FROM notes WHERE path NOT IN (SELECT path FROM seen); DROP TABLE seen");
    // A rename can temporarily produce the same ID at two paths. Check only
    // after removing stale paths so the order of directory entries is irrelevant.
    {
        const dup = try db.prepare("SELECT id,group_concat(path, ', ') FROM notes GROUP BY id HAVING count(*)>1 LIMIT 1");
        defer dup.close();
        if (try dup.next()) {
            try ctx.printError("Duplicate ID {s} in {s}\n", .{ dup.text(0), dup.text(1) });
            return error.DuplicateNoteId;
        }
    }
    try db.exec("COMMIT");
    return updated;
}

pub fn report(ctx: *th.Context, db: Db, updated: usize) !void {
    const counts = .{
        .notes = try db.scalar("SELECT COUNT(*) FROM notes"),
        .updated = updated,
        .tags = try db.scalar("SELECT COUNT(DISTINCT tag) FROM tags"),
        .subjects = try db.scalar("SELECT COUNT(DISTINCT subject) FROM headings"),
        .links = try db.scalar("SELECT COUNT(*) FROM links"),
        .tasks = try db.scalar("SELECT COUNT(*) FROM tasks"),
    };
    if (ctx.hasOption("json")) return ctx.print("{f}\n", .{std.json.fmt(counts, .{})});
    try ctx.print("{d} notes ({d} indexed), {d} tags, {d} subjects, {d} links, {d} tasks\n", .{ counts.notes, counts.updated, counts.tags, counts.subjects, counts.links, counts.tasks });
    if (ctx.hasOption("stats")) return;
    const q = try db.prepare(
        \\SELECT 'tag',tag,count(DISTINCT note) FROM tags GROUP BY tag
        \\UNION ALL SELECT 'subject',subject,count(DISTINCT note) FROM headings GROUP BY subject
        \\ORDER BY 1,2
    );
    defer q.close();
    while (try q.next()) try ctx.print("{s}\t{s}\t{d}\n", .{ q.text(0), q.text(1), q.int(2) });
}

pub fn tasks(ctx: *th.Context, db: Db) !void {
    const filter: i64 = if (ctx.hasOption("done")) 1 else if (ctx.hasOption("open")) 0 else -1;
    const q = try db.prepare(
        \\SELECT n.path,t.line,t.done,t.text FROM tasks t JOIN notes n ON t.note=n.rowid
        \\WHERE (?1=-1 OR t.done=?1) ORDER BY t.done,n.path,t.line
    );
    defer q.close();
    try q.number(1, filter);
    while (try q.next()) {
        const t = .{ .path = q.text(0), .line = q.int(1), .done = q.int(2) == 1, .text = q.text(3) };
        if (ctx.hasOption("json")) {
            try ctx.print("{f}\n", .{std.json.fmt(t, .{})});
        } else {
            try ctx.print("{s}:{d} [{s}] {s}\n", .{ t.path, t.line, if (t.done) "x" else " ", t.text });
        }
    }
}

test "v1 indexes are invalidated inside the sync transaction, with rollback" {
    const db = try Db.open(":memory:", false);
    defer db.close();
    try schema(db, true);
    try db.exec(
        \\PRAGMA foreign_keys=ON;
        \\ALTER TABLE notes DROP COLUMN kind;
        \\PRAGMA user_version=1;
        \\INSERT INTO notes VALUES(1,'a.md','a','A','2026-12-01',32);
        \\INSERT INTO docs(rowid,title,body) VALUES(1,'A','previous');
        \\INSERT INTO tags VALUES(1,'previous');
        \\BEGIN IMMEDIATE;
    );
    try schema(db, true);
    try std.testing.expectEqual(2, try db.scalar("PRAGMA user_version"));
    try std.testing.expectEqual(0, try db.scalar("SELECT count(kind) FROM notes"));
    try std.testing.expectEqual(0, try db.scalar("SELECT count(*) FROM docs"));
    try std.testing.expectEqual(0, try db.scalar("SELECT count(*) FROM tags"));
    try db.exec("ROLLBACK");
    try std.testing.expectEqual(1, try db.scalar("PRAGMA user_version"));
    try std.testing.expectEqual(1, try db.scalar("SELECT count(*) FROM notes"));
    try check(db);
}
