// Narrow SQLite interface. All bound text is borrowed until statement finalization.
const std = @import("std");
const Handle = opaque {};
const Stmt = opaque {};
const Text = []const u8;
const readonly = 1;
const readwrite = 2;
const create_file = 4;
const nofollow = 0x01000000;
extern fn sqlite3_open_v2([*:0]const u8, *?*Handle, c_int, ?[*:0]const u8) c_int;
extern fn sqlite3_close(*Handle) c_int;
extern fn sqlite3_busy_timeout(*Handle, c_int) c_int;
extern fn sqlite3_prepare_v2(*Handle, [*]const u8, c_int, *?*Stmt, ?*?[*]const u8) c_int;
extern fn sqlite3_finalize(*Stmt) c_int;
extern fn sqlite3_step(*Stmt) c_int;
extern fn sqlite3_bind_text(*Stmt, c_int, [*]const u8, c_int, ?*const fn (?*anyopaque) callconv(.c) void) c_int;
extern fn sqlite3_bind_int64(*Stmt, c_int, i64) c_int;
extern fn sqlite3_column_text(*Stmt, c_int) ?[*]const u8;
extern fn sqlite3_column_bytes(*Stmt, c_int) c_int;
extern fn sqlite3_column_int64(*Stmt, c_int) i64;
extern fn sqlite3_exec(*Handle, [*:0]const u8, ?*const fn (?*anyopaque, c_int, [*]?[*:0]u8, [*]?[*:0]u8) callconv(.c) c_int, ?*anyopaque, ?*?[*:0]u8) c_int;
extern fn sqlite3_errmsg(*Handle) [*:0]const u8;

pub const Db = struct {
    ptr: *Handle,

    pub fn open(path: [:0]const u8, read_only: bool) !Db {
        var handle: ?*Handle = null;
        const mode: c_int = if (read_only) readonly else readwrite | create_file;
        const rc = sqlite3_open_v2(path.ptr, &handle, mode | nofollow, null);
        const db: Db = .{ .ptr = handle orelse return error.SqliteOpenFailed };
        errdefer db.close();
        if (rc != 0) return error.SqliteOpenFailed;
        if (sqlite3_busy_timeout(db.ptr, 5000) != 0) return error.SqliteBusyTimeout;
        return db;
    }

    pub fn close(db: Db) void {
        _ = sqlite3_close(db.ptr);
    }

    pub fn message(db: Db) Text {
        return std.mem.span(sqlite3_errmsg(db.ptr));
    }

    pub fn exec(db: Db, sql: [:0]const u8) !void {
        if (sqlite3_exec(db.ptr, sql.ptr, null, null, null) != 0) return error.SqliteExec;
    }

    pub fn prepare(db: Db, sql: Text) !Statement {
        var stmt: ?*Stmt = null;
        if (sqlite3_prepare_v2(db.ptr, sql.ptr, @intCast(sql.len), &stmt, null) != 0) return error.SqlitePrepare;
        return .{ .ptr = stmt orelse return error.EmptyStatement };
    }

    pub fn scalar(db: Db, sql: Text) !i64 {
        const q = try db.prepare(sql);
        defer q.close();
        if (!try q.next()) return error.NoRows;
        return q.int(0);
    }

    pub fn run(db: Db, sql: Text, args: anytype) !void {
        const q = try db.prepare(sql);
        defer q.close();
        inline for (args, 1..) |arg, n| {
            switch (@typeInfo(@TypeOf(arg))) {
                .int, .comptime_int => try q.number(n, @intCast(arg)),
                else => try q.bind(n, arg),
            }
        }
        if (try q.next()) return error.UnexpectedRow;
    }
};

pub const Statement = struct {
    ptr: *Stmt,

    pub fn close(q: Statement) void {
        _ = sqlite3_finalize(q.ptr);
    }

    pub fn next(q: Statement) !bool {
        return switch (sqlite3_step(q.ptr)) {
            100 => true,
            101 => false,
            else => error.SqliteStep,
        };
    }

    pub fn bind(q: Statement, n: usize, value: Text) !void {
        const p = if (value.len == 0) "".ptr else value.ptr;
        if (sqlite3_bind_text(q.ptr, @intCast(n), p, @intCast(value.len), null) != 0) return error.SqliteBind;
    }

    pub fn number(q: Statement, n: usize, value: i64) !void {
        if (sqlite3_bind_int64(q.ptr, @intCast(n), value) != 0) return error.SqliteBind;
    }

    pub fn text(q: Statement, n: c_int) Text {
        const p = sqlite3_column_text(q.ptr, n) orelse return "";
        return p[0..@intCast(sqlite3_column_bytes(q.ptr, n))];
    }

    pub fn int(q: Statement, n: c_int) i64 {
        return sqlite3_column_int64(q.ptr, n);
    }
};

test "bound values preserve empty text, embedded NUL, Unicode and signed fingerprints" {
    const db = try Db.open(":memory:", false);
    defer db.close();
    try db.exec("CREATE TABLE items(value TEXT NOT NULL, fingerprint INTEGER)");
    const label = "don't split\x00🌱";
    try db.run("INSERT INTO items VALUES (?,?)", .{ "", std.math.minInt(i64) });
    try db.run("INSERT INTO items VALUES (?,?)", .{ label, std.math.maxInt(i64) });
    const q = try db.prepare("SELECT value, fingerprint FROM items ORDER BY rowid");
    defer q.close();
    try std.testing.expect(try q.next());
    try std.testing.expectEqualStrings("", q.text(0));
    try std.testing.expectEqual(std.math.minInt(i64), q.int(1));
    try std.testing.expect(try q.next());
    try std.testing.expectEqualStrings(label, q.text(0));
    try std.testing.expectEqual(std.math.maxInt(i64), q.int(1));
    try std.testing.expect(!try q.next());
}

test "constraint and statement failures leave the connection usable" {
    const db = try Db.open(":memory:", false);
    defer db.close();
    try db.exec("CREATE TABLE items(id INTEGER PRIMARY KEY)");
    try std.testing.expectError(error.NoRows, db.scalar("SELECT id FROM items"));
    try std.testing.expectError(error.SqlitePrepare, db.prepare("SELECT * FROM missing"));
    try std.testing.expectError(error.SqliteBind, db.run("INSERT INTO items VALUES (?)", .{ 1, 2 }));
    try db.run("INSERT INTO items VALUES (?)", .{1});
    try std.testing.expectError(error.SqliteStep, db.run("INSERT INTO items VALUES (?)", .{1}));
    try std.testing.expectEqual(1, try db.scalar("SELECT COUNT(*) FROM items"));
}

test "read-only open neither creates a missing file nor mutates a real index" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(dir);
    const path = try std.fs.path.joinZ(t.allocator, &.{ dir, "data.db" });
    defer t.allocator.free(path);
    try t.expectError(error.SqliteOpenFailed, Db.open(path, true));
    try t.expectError(error.FileNotFound, tmp.dir.statFile(t.io, "data.db", .{}));
    {
        const db = try Db.open(path, false);
        defer db.close();
        try db.exec("CREATE TABLE notes(title); INSERT INTO notes VALUES('kept')");
    }
    const ro = try Db.open(path, true);
    defer ro.close();
    try t.expectError(error.SqliteExec, ro.exec("DELETE FROM notes"));
    try t.expectEqual(1, try ro.scalar("SELECT count(*) FROM notes WHERE title='kept'"));
}
