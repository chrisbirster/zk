const std = @import("std");
const th = @import("thrawn");
const Db = @import("sqlite.zig").Db;
const Text = []const u8;
const Allocator = std.mem.Allocator;

fn monthNumber(raw: Text) !Text {
    const names = [_]Text{
        "january", "february", "march",     "april",   "may",      "june",
        "july",    "august",   "september", "october", "november", "december",
    };
    const digits = "010203040506070809101112";
    for (names, 0..) |name, i| {
        const num = digits[i * 2 ..][0..2];
        if (std.ascii.eqlIgnoreCase(raw, name) or std.ascii.eqlIgnoreCase(raw, name[0..3]) or
            std.mem.eql(u8, raw, num) or (num[0] == '0' and std.mem.eql(u8, raw, num[1..]))) return num;
    }
    return error.InvalidMonth;
}

// Parameter binding protects SQL syntax. FTS5 has its own grammar, so quote
// each phrase separately and double literal quotes before joining with AND.
fn addPhrase(a: Allocator, fts: *std.ArrayList(u8), raw: Text) !void {
    const phrase = std.mem.trim(u8, raw, " \r\t\n");
    if (phrase.len == 0) return error.EmptySearchTerm;
    if (fts.items.len != 0) try fts.appendSlice(a, " AND ");
    try fts.append(a, '"');
    for (phrase) |c| {
        if (c == '"') try fts.append(a, '"');
        try fts.append(a, c);
    }
    try fts.append(a, '"');
}

const Query = struct {
    allocator: Allocator,
    sql: std.ArrayList(u8) = .empty,
    params: std.ArrayList(Text) = .empty,

    fn add(q: *Query, clause: Text, value: Text) !void {
        try q.sql.appendSlice(q.allocator, clause);
        try q.params.append(q.allocator, value);
    }
};

pub fn search(ctx: *th.Context, db: Db) !void {
    const a = ctx.allocator;
    var fts: std.ArrayList(u8) = .empty;
    defer fts.deinit(a);
    for (ctx.args) |arg| try addPhrase(a, &fts, arg);
    for ([_]Text{ "key", "keys" }) |opt| {
        var i: usize = 0;
        while (ctx.optionValueAt(opt, i)) |raw| : (i += 1) {
            var items = std.mem.splitScalar(u8, raw, ',');
            while (items.next()) |item| try addPhrase(a, &fts, item);
        }
    }

    var q = Query{ .allocator = a };
    defer q.sql.deinit(a);
    defer q.params.deinit(a);
    try q.sql.appendSlice(a, "SELECT n.title, n.id, n.path, n.date FROM notes n");
    if (fts.items.len != 0) {
        try q.add(" JOIN docs ON docs.rowid=n.rowid WHERE docs MATCH ?", fts.items);
    } else {
        try q.sql.appendSlice(a, " WHERE 1");
    }
    if (ctx.optionValue("type")) |value| {
        if (value.len == 0) return error.EmptyNoteType;
        try q.add(" AND n.kind=? COLLATE NOCASE", value);
    }
    if (ctx.optionValue("year")) |year| {
        if (year.len != 4) return error.InvalidYear;
        for (year) |digit| if (!std.ascii.isDigit(digit)) return error.InvalidYear;
        try q.add(" AND substr(n.date,1,4)=?", year);
    }
    if (ctx.optionValue("month")) |month| {
        try q.add(" AND substr(n.date,6,2)=?", try monthNumber(month));
    }
    if (ctx.optionValue("id")) |id| {
        if (std.mem.trim(u8, id, " \r\t\n").len == 0) return error.EmptyNoteId;
        if (ctx.hasOption("backlinks")) {
            try q.add(" AND n.rowid IN (SELECT note FROM links WHERE target=?)", id);
        } else {
            try q.add(" AND n.id=?", id);
        }
    } else if (ctx.hasOption("backlinks")) return error.BacklinksRequireId;
    for ([_]Text{ "tag", "tags" }) |opt| {
        var i: usize = 0;
        while (ctx.optionValueAt(opt, i)) |raw| : (i += 1) {
            var items = std.mem.splitScalar(u8, raw, ',');
            while (items.next()) |item| {
                const tag = std.mem.trimStart(u8, std.mem.trim(u8, item, " \r\t\n"), "#");
                if (tag.len == 0) return error.EmptyTag;
                try q.add(" AND n.rowid IN (SELECT note FROM tags WHERE tag=? COLLATE NOCASE)", tag);
            }
        }
    }

    try q.sql.appendSlice(a, if (fts.items.len != 0) " ORDER BY docs.rank, n.date DESC, n.path" else " ORDER BY n.date DESC, n.path");
    const stmt = try db.prepare(q.sql.items);
    defer stmt.close();
    for (q.params.items, 1..) |param, i| try stmt.bind(i, param);
    const json = ctx.hasOption("json");
    while (try stmt.next()) {
        const row = .{ .title = stmt.text(0), .id = stmt.text(1), .path = stmt.text(2), .date = stmt.text(3) };
        if (json) {
            try ctx.print("{f}\n", .{std.json.fmt(row, .{})});
        } else {
            try ctx.print("{s}\t{s}\t{s}\t{s}\n", .{ row.title, row.id, row.path, row.date });
        }
    }
}

test "month names and numbers normalize to ISO date fields" {
    try std.testing.expectEqualStrings("10", try monthNumber("October"));
    try std.testing.expectEqualStrings("05", try monthNumber("5"));
    try std.testing.expectEqualStrings("06", try monthNumber("06"));
    try std.testing.expectError(error.InvalidMonth, monthNumber("13"));
    try std.testing.expectError(error.InvalidMonth, monthNumber("0"));
}

test "literal FTS phrases cannot inject boolean operators" {
    const a = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    try addPhrase(a, &buf, "aws");
    try addPhrase(a, &buf, "  x\" OR \"y  ");
    try std.testing.expectEqualStrings("\"aws\" AND \"x\"\" OR \"\"y\"", buf.items);
    try std.testing.expectError(error.EmptySearchTerm, addPhrase(a, &buf, "  "));
}

test "combined filters return JSON lines for matching rows only" {
    const db = try Db.open(":memory:", false);
    defer db.close();
    try db.exec(
        \\CREATE TABLE notes(id, title, path, date);
        \\CREATE VIRTUAL TABLE docs USING fts5(title, body);
        \\CREATE TABLE tags(note, tag);
        \\INSERT INTO notes VALUES('a','Cloud', 'a.md', '2026-10-12'), ('b','No match', 'b.md', '2026-10-12');
        \\INSERT INTO docs VALUES('Cloud','AWS apple'), ('No match','AWS apple');
        \\INSERT INTO tags VALUES (1,'One'),(1,'two'),(2,'one');
    );
    const command: th.Command = .{ .name = "search" };
    var buf: [512]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    var ctx: th.Context = .{
        .allocator = std.testing.allocator,
        .root = &command,
        .command = &command,
        .command_path = &.{&command},
        .args = &.{"aws"},
        .options = &.{
            .{ .option = &.{ .long = "keys" }, .value = "apple" },
            .{ .option = &.{ .long = "tags" }, .value = "one, TWO" },
            .{ .option = &.{ .long = "month" }, .value = "OCTOBER" },
            .{ .option = &.{ .long = "json" } },
        },
        .stdout = &w,
        .stderr = &w,
    };
    try search(&ctx, db);
    try std.testing.expectEqualStrings("{\"title\":\"Cloud\",\"id\":\"a\",\"path\":\"a.md\",\"date\":\"2026-10-12\"}\n", w.buffered());
}
