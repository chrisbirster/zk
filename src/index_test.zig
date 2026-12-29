//! Exercise the real synchronization transaction with an isolated directory.
//! Inspect the committed rows directly to avoid a second CLI scan masking bugs.
const std = @import("std");
const th = @import("thrawn");
const Db = @import("sqlite.zig").Db;
const index = @import("index.zig");
const t = std.testing;
const io = t.io;
const Text = []const u8;

const Vault = struct {
    tmp: t.TmpDir,
    db: Db,

    fn init() !Vault {
        const db = try Db.open(":memory:", false);
        return .{ .tmp = t.tmpDir(.{}), .db = db };
    }

    fn deinit(self: *Vault) void {
        self.db.close();
        self.tmp.cleanup();
    }

    fn write(self: *Vault, name: Text, data: Text) !void {
        try self.tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
    }

    fn scan(self: *Vault, rebuild: bool) !usize {
        const path = try self.tmp.dir.realPathFileAlloc(io, ".", t.allocator);
        defer t.allocator.free(path);
        const cmd: th.Command = .{ .name = "index" };
        var buf: [2048]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buf);
        var ctx: th.Context = .{
            .allocator = t.allocator,
            .root = &cmd,
            .command = &cmd,
            .command_path = &.{&cmd},
            .args = &.{},
            .stdout = &writer,
            .stderr = &writer,
        };
        return index.sync(&ctx, self.db, io, path, rebuild);
    }
};

const original =
    \\---
    \\id: seed
    \\type: permanent
    \\title: Orchard
    \\tags: [fruit]
    \\---
    \\## Growing
    \\[[tree]]
    \\- [ ] Plant apples
;

test "incremental replacement removes prior text, metadata, tags, headings, links and tasks" {
    var v = try Vault.init();
    defer v.deinit();
    try v.write("a.md", original);
    try v.write("b.md", "Another note");
    try t.expectEqual(2, try v.scan(false));
    try t.expectEqual(0, try v.scan(false));
    try v.write("a.md", "Updated prose");
    try t.expectEqual(1, try v.scan(false));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM notes WHERE id='a.md' AND title='a.md' AND kind=''"));
    try t.expectEqual(0, try v.db.scalar("SELECT count(*) FROM docs WHERE docs MATCH 'Orchard OR apples'"));
    try t.expectEqual(2, try v.db.scalar("SELECT count(*) FROM docs WHERE docs MATCH 'Another OR Updated'"));
    inline for (.{ "tags", "headings", "links", "tasks" }) |table|
        try t.expectEqual(0, try v.db.scalar("SELECT count(*) FROM " ++ table));
    try index.check(v.db);
}

test "duplicate ID rolls back a full rebuild and the same connection can retry" {
    var v = try Vault.init();
    defer v.deinit();
    try v.write("seed.md", original);
    _ = try v.scan(false);
    try v.write("seed.md", "---\nid: seed\n---\nRevised");
    try v.write("copy.md", original);
    try t.expectError(error.DuplicateNoteId, v.scan(true));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM notes WHERE path='seed.md' AND title='Orchard'"));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM docs WHERE docs MATCH 'apples'"));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM tasks WHERE done=0"));
    try v.tmp.dir.deleteFile(io, "copy.md");
    try t.expectEqual(1, try v.scan(false));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM docs WHERE docs MATCH 'Revised'"));
}

test "failed v1 migration preserves the previous index and retries with type metadata" {
    var v = try Vault.init();
    defer v.deinit();
    try v.write("seed.md", original);
    _ = try v.scan(false);
    try v.db.exec("ALTER TABLE notes DROP COLUMN kind; PRAGMA user_version=1;");
    try v.write("bad.md", "bad\xff");
    try t.expectError(error.InvalidUtf8, v.scan(false));
    try t.expectEqual(1, try v.db.scalar("PRAGMA user_version"));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM tags WHERE tag='fruit'"));
    try v.tmp.dir.deleteFile(io, "bad.md");
    try t.expectEqual(1, try v.scan(false));
    try t.expectEqual(2, try v.db.scalar("PRAGMA user_version"));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM notes WHERE kind='permanent'"));
    try t.expectEqual(0, try v.scan(false));
}

test "rebuild refuses unrelated and future databases without altering their data" {
    var v = try Vault.init();
    defer v.deinit();
    try v.db.exec("CREATE TABLE unrelated(value TEXT); INSERT INTO unrelated VALUES('keep');");
    try t.expectError(error.UnrecognizedIndex, v.scan(true));
    try v.db.exec("PRAGMA application_id=1514877745; PRAGMA user_version=99;");
    try t.expectError(error.UnsupportedIndexVersion, v.scan(true));
    try t.expectEqual(99, try v.db.scalar("PRAGMA user_version"));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM unrelated WHERE value='keep'"));
}

test "index check detects a misassigned search document even when row counts match" {
    var v = try Vault.init();
    defer v.deinit();
    try v.write("seed.md", original);
    _ = try v.scan(false);
    // A stale document can keep its valid row ID, or have a dangling ID
    // while retaining its original title. Both corrupt search results.
    try v.db.exec("UPDATE docs SET title='Other'");
    try t.expectError(error.InconsistentIndex, index.check(v.db));
    try v.db.exec("UPDATE docs SET title='Orchard', rowid=17");
    try t.expectError(error.InconsistentIndex, index.check(v.db));
}

test "index check finds orphaned metadata even when the full text index is healthy" {
    var v = try Vault.init();
    defer v.deinit();
    _ = try v.scan(false);
    try v.db.exec("PRAGMA foreign_keys=OFF; INSERT INTO tags VALUES(17,'stale');");
    try t.expectError(error.InconsistentIndex, index.check(v.db));
}

test "rebuild recovers search and all derived tables from stray rows" {
    var v = try Vault.init();
    defer v.deinit();
    try v.write("seed.md", original);
    _ = try v.scan(false);
    try v.db.exec(
        \\PRAGMA foreign_keys=OFF;
        \\UPDATE docs SET rowid=17, title='Ghost';
        \\INSERT INTO tags VALUES(17,'stale');
        \\INSERT INTO headings VALUES(17,'stale');
        \\INSERT INTO links VALUES(17,'stale');
        \\INSERT INTO tasks VALUES(17,4,1,'stale');
    );
    try t.expectEqual(1, try v.scan(true));
    try index.check(v.db);
    try t.expectEqual(0, try v.db.scalar("SELECT count(*) FROM docs WHERE docs MATCH 'Ghost'"));
    try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM docs WHERE docs MATCH 'Orchard'"));
    inline for (.{ "tags", "headings", "links", "tasks" }) |table|
        try t.expectEqual(1, try v.db.scalar("SELECT count(*) FROM " ++ table));
}
