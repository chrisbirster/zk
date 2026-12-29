//! Offline discovery over the current Markdown index. No recommendations or
//! review progress are written to the user's notes.
const std = @import("std");
const th = @import("thrawn");
const Db = @import("sqlite.zig").Db;
const Kind = @import("templates.zig").Kind;
const Text = []const u8;

const Action = enum { stats, tags, subjects, graph, recent, review, related, suggest };

pub fn run(ctx: *th.Context, init: std.process.Init, db: Db, vault: Text) !void {
    _ = init;
    _ = vault;
    return query(ctx, db);
}

fn query(ctx: *th.Context, db: Db) !void {
    const action = std.meta.stringToEnum(Action, ctx.command.name) orelse return error.UnknownAction;
    // Keep the counts, graph nodes/edges and multi-step ranking on a
    // consistent snapshot if another command updates the index concurrently.
    try db.exec("BEGIN");
    defer db.exec("ROLLBACK") catch {};
    switch (action) {
        .stats => try stats(ctx, db),
        .tags, .subjects => try catalog(ctx, db, action),
        .graph => try graph(ctx, db),
        .recent, .review => try timeline(ctx, db, action, try limit(ctx)),
        .related, .suggest => try recommend(ctx, db, action, try limit(ctx)),
    }
}

fn limit(ctx: *th.Context) !i64 {
    const raw = ctx.optionValue("limit") orelse return 10;
    for (raw) |c| if (!std.ascii.isDigit(c)) return error.InvalidLimit;
    const count = std.fmt.parseInt(i32, raw, 10) catch return error.InvalidLimit;
    if (count <= 0) return error.InvalidLimit;
    return count;
}

fn jsonLine(ctx: *th.Context, value: anytype) !void {
    try ctx.print("{f}\n", .{std.json.fmt(value, .{})});
}

fn stats(ctx: *th.Context, db: Db) !void {
    const tasks = try db.scalar("SELECT count(*) FROM tasks");
    const done = try db.scalar("SELECT count(*) FROM tasks WHERE done=1");
    const counts = .{
        .notes = try db.scalar("SELECT count(*) FROM notes"),
        .tags = try db.scalar("SELECT count(DISTINCT tag) FROM tags"),
        .subjects = try db.scalar("SELECT count(DISTINCT subject) FROM headings"),
        .links = try db.scalar("SELECT count(*) FROM links"),
        .broken = try db.scalar("SELECT count(*) FROM links WHERE NOT EXISTS (SELECT 1 FROM notes WHERE id=target)"),
        .orphans = try db.scalar("SELECT count(*) " ++ @import("navigation.zig").orphan_filter),
        .tasks = tasks,
        .open = tasks - done,
        .done = done,
    };
    if (ctx.hasOption("json")) return jsonLine(ctx, counts);
    inline for (comptime std.meta.fieldNames(@TypeOf(counts))) |field| {
        try ctx.print("{s}\t{d}\n", .{ field, @field(counts, field) });
    }
}

fn catalog(ctx: *th.Context, db: Db, action: Action) !void {
    const q = try db.prepare(if (action == .tags)
        "SELECT min(tag COLLATE BINARY), count(DISTINCT note) FROM tags GROUP BY tag ORDER BY 2 DESC, 1 COLLATE NOCASE"
    else
        "SELECT subject, count(DISTINCT note) FROM headings GROUP BY subject ORDER BY 2 DESC, 1");
    defer q.close();
    while (try q.next()) {
        if (!ctx.hasOption("json")) {
            try ctx.print("{s}\t{d}\n", .{ q.text(0), q.int(1) });
        } else if (action == .tags) {
            try jsonLine(ctx, .{ .tag = q.text(0), .count = q.int(1) });
        } else {
            try jsonLine(ctx, .{ .subject = q.text(0), .count = q.int(1) });
        }
    }
}

// Stream nodes before edges to retain isolated notes. Broken targets are
// explicit, dashed nodes. JSON string quoting also protects DOT quoted IDs,
// including backslashes, newlines, quotes, and Graphviz label substitutions.
fn graph(ctx: *th.Context, db: Db) !void {
    const json = ctx.hasOption("json");
    const nodes = try db.prepare(
        \\SELECT id,title,path,0 FROM notes
        \\UNION ALL
        \\SELECT DISTINCT target,target,'',1 FROM links WHERE NOT EXISTS (SELECT 1 FROM notes WHERE id=target)
        \\ORDER BY 1
    );
    defer nodes.close();
    const edges = try db.prepare("SELECT n.id,l.target FROM links l JOIN notes n ON n.rowid=l.note ORDER BY 1,2");
    defer edges.close();
    try ctx.stdout.writeAll(if (json) "{\"nodes\":[" else "digraph zk {\n");
    var comma = false;
    while (try nodes.next()) {
        const node = .{ .id = nodes.text(0), .title = nodes.text(1), .path = nodes.text(2), .missing = nodes.int(3) == 1 };
        if (json) {
            if (comma) try ctx.stdout.writeAll(",");
            try ctx.print("{f}", .{std.json.fmt(node, .{})});
            comma = true;
        } else {
            try ctx.print("  {f} [label={f}{s}];\n", .{
                std.json.fmt(node.id, .{}),                          std.json.fmt(node.title, .{}),
                if (node.missing) ",style=dashed,color=red" else "",
            });
        }
    }
    if (json) try ctx.stdout.writeAll("],\"edges\":[");
    comma = false;
    while (try edges.next()) {
        const edge = .{ .source = edges.text(0), .target = edges.text(1) };
        if (json) {
            if (comma) try ctx.stdout.writeAll(",");
            try ctx.print("{f}", .{std.json.fmt(edge, .{})});
            comma = true;
        } else {
            try ctx.print("  {f} -> {f};\n", .{ std.json.fmt(edge.source, .{}), std.json.fmt(edge.target, .{}) });
        }
    }
    try ctx.stdout.writeAll(if (json) "]}\n" else "}\n");
}

// Rotate by one batch at UTC midnight. An unchanged vault gives the same
// results on repeat calls and eventually visits every eligible note, even
// if the final batch has to wrap around to the beginning.
const review_sql =
    \\WITH pool AS (
    \\  SELECT title,id,path,date,
    \\         row_number() OVER (ORDER BY julianday(date),id)-1 AS pos,
    \\         count(*) OVER () AS size
    \\  FROM notes WHERE date(date) IS NULL OR date(date)<=date('now')
    \\)
    \\SELECT title,id,path,date FROM pool
    \\ORDER BY (pos+size-(unixepoch()/86400 * min(size,?1))%size)%size LIMIT ?1
;

fn timeline(ctx: *th.Context, db: Db, action: Action, count: i64) !void {
    const q = try db.prepare(if (action == .review) review_sql else "SELECT title,id,path,date FROM notes ORDER BY julianday(date) DESC,id LIMIT ?1");
    defer q.close();
    try q.number(1, count);
    while (try q.next()) {
        const row = .{ .title = q.text(0), .id = q.text(1), .path = q.text(2), .date = q.text(3) };
        if (ctx.hasOption("json")) {
            try jsonLine(ctx, row);
        } else {
            try ctx.print("{s}\t{s}\t{s}\t{s}\n", .{ row.title, row.id, row.path, row.date });
        }
    }
}

// Tokenize just the selected note with the same FTS5 tokenizer as search.
// Scanning an fts5vocab instance table for the entire vault on every query
// would be expensive. All temporary objects are rolled back after output.
fn keywords(db: Db, source: i64) !void {
    try db.exec(
        \\CREATE TEMP TABLE prompts(kind TEXT,subject TEXT,PRIMARY KEY(kind,subject));
        \\CREATE VIRTUAL TABLE temp.focus USING fts5(title,body);
        \\CREATE VIRTUAL TABLE temp.tokens USING fts5vocab(focus,'instance');
    );
    // Empty templates should not make every daily note look related. The
    // second document supplies the prompt vocabulary for this note's type.
    for (std.meta.tags(Kind)) |kind| {
        var lines = std.mem.tokenizeScalar(u8, kind.body(), '\n');
        while (lines.next()) |line| {
            const subject = std.mem.cutPrefix(u8, line, "## ") orelse continue;
            try db.run("INSERT INTO prompts VALUES (?,?)", .{ @tagName(kind), subject });
        }
    }
    try db.run("INSERT INTO temp.focus(rowid,title,body) SELECT 1,title,substr(body,1,32768) FROM docs WHERE rowid=?", .{source});
    try db.run("INSERT INTO temp.focus(rowid,body) SELECT 2,group_concat(subject,' ') FROM prompts WHERE kind=(SELECT kind FROM notes WHERE rowid=?)", .{source});
    // Don't mistake the literal IDs of linked notes for tag candidates.
    try db.run("INSERT INTO temp.focus(body) SELECT target FROM links WHERE note=?", .{source});
    try db.exec(
        \\CREATE TEMP TABLE keywords AS
        \\SELECT term,sum(CASE WHEN col='title' THEN 4 ELSE 1 END) AS weight
        \\FROM temp.tokens
        \\WHERE doc=1 AND length(term) BETWEEN 3 AND 28 AND term NOT GLOB '[0-9]*'
        \\  AND (col='title' OR term NOT IN (SELECT term FROM temp.tokens WHERE doc<>1))
        \\  AND term NOT IN ('the','and','that','this','with','for','are','from','was','has','have',
        \\    'how','why','can','not','but','you','your','our','their','they','its','into','what','when',
        \\    'where','who','which','there','then','will','about','also','more','some','using','use',
        \\    'http','https','www','com','note','notes','links','references','source','sources')
        \\GROUP BY term ORDER BY weight DESC,min(offset),term LIMIT 12;
    );
}

// Score each signal independently to avoid multiplying counts when notes
// share several tags and links. Token matches are bounded to 12 FTS lookups.
const ranking_sql =
    \\CREATE TEMP TABLE ranked AS
    \\WITH subjects AS (
    \\  SELECT h.note,h.subject FROM headings h JOIN notes n ON n.rowid=h.note
    \\  WHERE NOT EXISTS (SELECT 1 FROM prompts p WHERE p.kind=n.kind AND p.subject=h.subject)
    \\), signals(note,reason,points) AS (
    \\  SELECT n.rowid,'outgoing',8 FROM links l JOIN notes n ON n.id=l.target WHERE l.note=?1
    \\  UNION ALL
    \\  SELECT note,'incoming',8 FROM links WHERE target=?2
    \\  UNION ALL
    \\  SELECT note,'tag',4*count(DISTINCT tag) FROM tags
    \\    WHERE tag IN (SELECT tag FROM tags WHERE note=?1) GROUP BY note
    \\  UNION ALL
    \\  SELECT note,'subject',3*count(*) FROM subjects
    \\    WHERE subject IN (SELECT subject FROM subjects WHERE note=?1) GROUP BY note
    \\  UNION ALL
    \\  SELECT note,'reference',2*count(*) FROM links
    \\    WHERE target IN (SELECT target FROM links WHERE note=?1) GROUP BY note
    \\  UNION ALL
    \\  SELECT docs.rowid,'text',count(*) FROM keywords CROSS JOIN docs
    \\    WHERE docs MATCH ('"'||term||'"') GROUP BY docs.rowid
    \\)
    \\SELECT note,sum(points) AS score,group_concat(reason ORDER BY reason) AS reasons
    \\FROM signals WHERE note<>?1 GROUP BY note
;

const related_sql =
    \\SELECT 'related',n.id,n.title,n.path,r.score,r.reasons
    \\FROM ranked r JOIN notes n ON n.rowid=r.note ORDER BY r.score DESC,n.id LIMIT ?1
;

// Suggest unused tags (including terms from an otherwise unconnected note)
// and new connections only. Interleave both lists under one overall limit.
const suggest_sql =
    \\WITH tag_votes(tag,points,neighbor) AS (
    \\  SELECT term,weight,NULL FROM keywords
    \\  UNION ALL
    \\  SELECT DISTINCT t.tag,r.score,r.note FROM ranked r JOIN tags t ON t.note=r.note
    \\), ideas(kind,id,title,path,score,reasons) AS (
    \\  SELECT 'tag',min(tag COLLATE BINARY),'','',sum(points),
    \\         CASE WHEN max(neighbor IS NULL) THEN 'text' ELSE 'neighbor' END FROM tag_votes
    \\  WHERE tag COLLATE NOCASE NOT IN (SELECT tag FROM tags WHERE note=?2)
    \\  GROUP BY tag COLLATE NOCASE
    \\  UNION ALL
    \\  SELECT 'link',n.id,n.title,n.path,r.score,r.reasons FROM ranked r JOIN notes n ON n.rowid=r.note
    \\  WHERE NOT EXISTS (SELECT 1 FROM links WHERE note=?2 AND target=n.id)
    \\    AND NOT EXISTS (SELECT 1 FROM links WHERE note=n.rowid AND target=?3)
    \\)
    \\SELECT * FROM ideas ORDER BY row_number() OVER (PARTITION BY kind ORDER BY score DESC,id),kind LIMIT ?1
;

fn recommend(ctx: *th.Context, db: Db, action: Action, count: i64) !void {
    const id = ctx.args[0];
    const source = blk: {
        const lookup = try db.prepare("SELECT rowid FROM notes WHERE id=?");
        defer lookup.close();
        try lookup.bind(1, id);
        if (!try lookup.next()) {
            try ctx.printError("No note with ID {s}.\n", .{id});
            return error.NoteNotFound;
        }
        break :blk lookup.int(0);
    };
    try keywords(db, source);
    try db.run(ranking_sql, .{ source, id });
    const q = try db.prepare(if (action == .related) related_sql else suggest_sql);
    defer q.close();
    try q.number(1, count);
    if (action == .suggest) {
        try q.number(2, source);
        try q.bind(3, id);
    }
    while (try q.next()) {
        const kind = q.text(0);
        if (std.mem.eql(u8, kind, "tag")) {
            if (ctx.hasOption("json")) {
                try jsonLine(ctx, .{ .kind = kind, .tag = q.text(1), .score = q.int(4), .reasons = q.text(5) });
            } else try ctx.print("tag\t{s}\t{d}\t{s}\n", .{ q.text(1), q.int(4), q.text(5) });
        } else if (ctx.hasOption("json")) {
            try jsonLine(ctx, .{ .kind = kind, .id = q.text(1), .title = q.text(2), .path = q.text(3), .score = q.int(4), .reasons = q.text(5) });
        } else {
            if (action == .suggest) try ctx.stdout.writeAll("link\t");
            try ctx.print("{s}\t{s}\t{s}\t{d}\t{s}\n", .{ q.text(2), q.text(1), q.text(3), q.int(4), q.text(5) });
        }
    }
}

const Fixture = @import("query_testing.zig").Fixture;

test "one missing graph node can be referenced by several notes and JSON preserves labels" {
    var f = try Fixture.init(
        \\INSERT INTO notes(path,id,title,date,fingerprint) VALUES
        \\ ('a.md','a','A','',0),('b.md','b','B','',0),('c.md','c','C','',0);
        \\INSERT INTO links VALUES (1,'missing'),(2,'missing'),(2,'b');
    );
    defer f.db.close();
    const label = "Changes \"α\"\nD:\\draft";
    try f.db.run("UPDATE notes SET title=? WHERE id='a'", .{label});
    const Graph = struct {
        nodes: []const struct { id: Text, title: Text, path: Text, missing: bool },
        edges: []const struct { source: Text, target: Text },
    };
    const bytes = try f.invoke(query, &.{ "graph", "--json" });
    const parsed = try std.json.parseFromSlice(Graph, std.testing.allocator, bytes, .{});
    defer parsed.deinit();
    const g = parsed.value;
    try std.testing.expectEqual(4, g.nodes.len);
    try std.testing.expectEqual(3, g.edges.len);
    try std.testing.expectEqualStrings(label, g.nodes[0].title);
    try std.testing.expectEqualStrings("c", g.nodes[2].id);
    try std.testing.expect(!g.nodes[2].missing);
    try std.testing.expect(g.nodes[3].missing);
    try std.testing.expectEqualStrings("missing", g.nodes[3].id);
}

test "related combines independent signals once and orders tied matches by ID" {
    var f = try Fixture.init(
        \\INSERT INTO notes(path,id,title,date,fingerprint) VALUES
        \\ ('s.md','s','S','',0),('b.md','b','B','',0),('a.md','a','A','',0),('c.md','c','C','',0);
        \\INSERT INTO docs(rowid,title,body) SELECT rowid,title,'' FROM notes;
        \\INSERT INTO tags VALUES(1,'Zig'),(1,'zig'),(2,'zig'),(2,'ZIG'),(3,'zig'),(4,'Zig');
        \\INSERT INTO headings VALUES(1,'Memory'),(4,'Memory');
        \\INSERT INTO links VALUES(1,'reference'),(4,'reference');
    );
    defer f.db.close();
    const output = try f.invoke(query, &.{ "related", "s" });
    var rows = std.mem.tokenizeScalar(u8, output, '\n');
    const top = rows.next() orelse return error.MissingResult;
    try std.testing.expect(std.mem.startsWith(u8, top, "C\tc\t"));
    try std.testing.expect(std.mem.endsWith(u8, top, "\treference,subject,tag"));
    const a = rows.next() orelse return error.MissingResult;
    const b = rows.next() orelse return error.MissingResult;
    try std.testing.expect(std.mem.startsWith(u8, a, "A\ta\ta.md\t"));
    try std.testing.expect(std.mem.startsWith(u8, b, "B\tb\tb.md\t"));
    try std.testing.expectEqualStrings(a["A\ta\ta.md\t".len..], b["B\tb\tb.md\t".len..]);
    try std.testing.expect(rows.next() == null);
}

test "suggest skips one-way connections but retains their unused tags" {
    var f = try Fixture.init(
        \\INSERT INTO notes(path,id,title,date,fingerprint) VALUES
        \\ ('s.md','s','S','',0),('b.md','b','B','',0),('a.md','a','A','',0);
        \\INSERT INTO docs(rowid,title,body) SELECT rowid,title,'' FROM notes;
        \\INSERT INTO links VALUES(1,'a'),(2,'s');
        \\INSERT INTO tags VALUES(1,'Cloud'),(2,'cloud'),(2,'Cold'),(3,'COLD');
    );
    defer f.db.close();
    const output = try f.invoke(query, &.{ "suggest", "s" });
    var rows = std.mem.tokenizeScalar(u8, output, '\n');
    const only = rows.next() orelse return error.MissingResult;
    try std.testing.expect(std.ascii.startsWithIgnoreCase(only, "tag\tcold\t"));
    try std.testing.expect(rows.next() == null);
}

test "a failed recommendation write leaves the same connection ready for a new query" {
    var f = try Fixture.init(
        \\INSERT INTO notes(path,id,title,date,fingerprint) VALUES
        \\ ('a.md','a','A','',0),('b.md','b',printf('%5000s','B'),'',0);
        \\INSERT INTO docs(rowid,title,body) SELECT rowid,title,'' FROM notes;
        \\INSERT INTO links VALUES(1,'b');
    );
    defer f.db.close();
    try std.testing.expectError(error.WriteFailed, f.invoke(query, &.{ "related", "a" }));
    try std.testing.expectEqual(0, try f.db.scalar("SELECT count(*) FROM sqlite_temp_schema"));
    const reverse = try f.invoke(query, &.{ "related", "b" });
    try std.testing.expect(std.mem.startsWith(u8, reverse, "A\ta\t"));
    try std.testing.expectEqual(1, try f.db.scalar("SELECT count(*) FROM links"));
}

test "recent compares instants across offsets while review keeps undated notes" {
    var f = try Fixture.init(
        \\INSERT INTO notes(path,id,title,date,fingerprint) VALUES
        \\ ('a.md','a','A','2020-01-01T02:00:00+05:00',0),
        \\ ('b.md','b','B','2019-12-31T23:00:00Z',0),('c.md','c','C','',0);
    );
    defer f.db.close();
    const recent = try f.invoke(query, &.{ "recent", "--limit=1" });
    try std.testing.expect(std.mem.startsWith(u8, recent, "B\tb\t"));
    const review = try f.invoke(query, &.{ "review", "--limit=5" });
    try std.testing.expectEqual(3, std.mem.count(u8, review, "\n"));
    try std.testing.expect(std.mem.find(u8, review, "C\tc\tc.md\t\n") != null);
}

test "discovery enforces integer limits and recovers after an invalid request" {
    var f = try Fixture.init(
        \\WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<11)
        \\INSERT INTO notes(path,id,title,date,fingerprint) SELECT i||'.md',i,i,'',0 FROM seq;
    );
    defer f.db.close();
    for ([_]Text{ "", "0", "+1", "1.5", " 2", "1_0", "2147483648" }) |bad| {
        try std.testing.expectError(error.InvalidLimit, f.invoke(query, &.{ "recent", "--limit", bad }));
    }
    try std.testing.expectEqual(10, std.mem.count(u8, try f.invoke(query, &.{"recent"}), "\n"));
    try std.testing.expectEqual(11, std.mem.count(u8, try f.invoke(query, &.{ "recent", "--limit=2147483647" }), "\n"));
}
