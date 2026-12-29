//! Small, line-oriented Markdown reader for the local index.
const std = @import("std");
const mem = std.mem;
const Text = []const u8;
const Set = std.array_hash_map.String(void);

pub const Note = struct {
    id: Text,
    title: Text,
    date: Text = "",
    kind: Text = "",
    tags: []const Text = &.{},
    headings: []const Text = &.{},
    links: []const Text = &.{},
    tasks: []const Task = &.{},
    body: Text,
};

pub const Task = struct { line: usize, done: bool, text: Text };

/// The note borrows filename, raw, and allocations from the per-note arena.
/// Keep the body intact for full-text search, including code examples.
pub fn parse(allocator: mem.Allocator, filename: Text, raw: Text) !Note {
    const source = mem.cutPrefix(u8, raw, "\xef\xbb\xbf") orelse raw;
    var note: Note = .{ .id = filename, .title = filename, .body = source };
    var tags: Set = .empty;
    var headings: Set = .empty;
    var links: Set = .empty;
    var tasks: std.ArrayList(Task) = .empty;
    var number: usize = 0;

    // A horizontal rule without a closing delimiter is ordinary Markdown.
    var scan = mem.splitScalar(u8, source, '\n');
    if (mem.eql(u8, trim(scan.first()), "---")) {
        const rest = scan.rest();
        var count: usize = 1;
        while (scan.next()) |line| {
            count += 1;
            if (!mem.eql(u8, trim(line), "---")) continue;
            note.body = scan.rest();
            number = count;
            try metadata(allocator, rest, &note, &tags);
            break;
        }
    }

    var fence: Text = "";
    var lines = mem.splitScalar(u8, note.body, '\n');
    while (lines.next()) |line| {
        number += 1;
        const s = trim(line);
        if (s.len == 0) continue;
        if (fence.len != 0) {
            if (mem.startsWith(u8, s, fence) and mem.trimStart(u8, s, fence[0..1]).len == 0) fence = "";
            continue;
        }
        if (s[0] == '`' or s[0] == '~') {
            const run = mem.findNone(u8, s, s[0..1]) orelse s.len;
            if (run >= 3) {
                fence = s[0..run];
                continue;
            }
        }
        if (heading(s)) |title| try headings.put(allocator, title, {});
        if (checkbox(s, number)) |task| try tasks.append(allocator, task);
        try inlineFields(allocator, s, &tags, &links);
    }
    note.tags = tags.keys();
    note.headings = headings.keys();
    note.links = links.keys();
    note.tasks = tasks.items;
    return note;
}

fn trim(s: Text) Text {
    return mem.trim(u8, s, " \t\r");
}

fn scalar(a: mem.Allocator, s: Text) !Text {
    if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') {
        return std.json.parseFromSliceLeaky(Text, a, s, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => s,
        };
    }
    if (s.len >= 2 and s[0] == '\'' and s[s.len - 1] == '\'')
        return mem.replaceOwned(u8, a, s[1 .. s.len - 1], "''", "'");
    return s;
}

fn addTag(a: mem.Allocator, tags: *Set, s: Text) !void {
    const tag = mem.trimStart(u8, trim(try scalar(a, trim(s))), "#");
    if (tag.len != 0) try tags.put(a, tag, {});
}

// Split flow sequences only on unquoted commas.
fn tagList(a: mem.Allocator, tags: *Set, value: Text) !void {
    const list = if (value.len >= 2 and value[0] == '[' and value[value.len - 1] == ']') value[1 .. value.len - 1] else value;
    var quote: u8 = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i < list.len) : (i += 1) {
        const c = list[i];
        if (quote != 0) {
            if (c == '\\' and quote == '"') {
                i += 1;
            } else if (c == '\'' and quote == '\'' and i + 1 < list.len and list[i + 1] == '\'') {
                i += 1; // A doubled single quote represents a literal apostrophe.
            } else if (c == quote) quote = 0;
        } else if (i == start and std.ascii.isWhitespace(c)) {
            start += 1;
        } else if (i == start and (c == '"' or c == '\'')) {
            quote = c;
        } else if (c == ',') {
            try addTag(a, tags, list[start..i]);
            start = i + 1;
        }
    }
    try addTag(a, tags, list[start..]);
}

fn metadata(a: mem.Allocator, header: Text, note: *Note, tags: *Set) !void {
    var list = false;
    var lines = mem.splitScalar(u8, header, '\n');
    while (lines.next()) |line| {
        const s = trim(line);
        if (mem.eql(u8, s, "---")) break;
        if (s.len == 0 or s[0] == '#') continue;
        if (list and mem.startsWith(u8, s, "- ")) {
            try addTag(a, tags, s[2..]);
            continue;
        }
        list = false;
        const key, const raw = mem.cutScalar(u8, s, ':') orelse continue;
        const value = trim(raw);
        if (mem.eql(u8, key, "tags")) {
            list = value.len == 0;
            if (!list) try tagList(a, tags, value);
        } else {
            const text = try scalar(a, value);
            if (text.len == 0) continue;
            if (mem.eql(u8, key, "id")) note.id = text;
            if (mem.eql(u8, key, "date")) note.date = text;
            if (mem.eql(u8, key, "title")) note.title = text;
            if (mem.eql(u8, key, "type")) note.kind = text;
        }
    }
}

fn heading(line: Text) ?Text {
    const depth = mem.findNone(u8, line, "#") orelse return null;
    if (depth == 0 or depth > 6 or !std.ascii.isWhitespace(line[depth])) return null;
    const title = trim(line[depth..]);
    const plain = mem.trimEnd(u8, title, "#");
    if (plain.len == 0) return null;
    return if (std.ascii.isWhitespace(plain[plain.len - 1])) trim(plain) else title;
}

fn checkbox(line: Text, number: usize) ?Task {
    const end = mem.findAny(u8, line, " \t") orelse return null;
    const marker = line[0..end];
    if (end != 1 or mem.findScalar(u8, "-+*", marker[0]) == null) {
        if (end < 2 or mem.findScalar(u8, ".)", marker[end - 1]) == null) return null;
        for (marker[0 .. end - 1]) |c| if (!std.ascii.isDigit(c)) return null;
    }
    const check = trim(line[end..]);
    if (check.len < 3 or check[0] != '[' or check[2] != ']') return null;
    if (check.len > 3 and !std.ascii.isWhitespace(check[3])) return null;
    const done = switch (check[1]) {
        ' ' => false,
        'x', 'X' => true,
        else => return null,
    };
    return .{ .line = number, .done = done, .text = trim(check[3..]) };
}

fn inlineFields(a: mem.Allocator, line: Text, tags: *Set, links: *Set) !void {
    var i: usize = 0;
    var code: usize = 0;
    var more_links = true;
    while (i < line.len) : (i += 1) {
        if (line[i] == '`') {
            const n = mem.findNone(u8, line[i..], "`") orelse break;
            if (code == 0) code = n else if (code == n) code = 0;
            i += n - 1;
        } else if (code != 0) {
            continue;
        } else if (line[i] == '\\') {
            i += 1;
        } else if (more_links and mem.startsWith(u8, line[i..], "[[")) {
            const end = mem.findPos(u8, line, i + 2, "]]") orelse {
                more_links = false;
                continue;
            };
            const target = line[i + 2 .. end];
            const id = trim(target[0 .. mem.findScalar(u8, target, '|') orelse target.len]);
            if (id.len != 0) try links.put(a, id, {});
            i = end + 1;
        } else if (line[i] == '#' and (i == 0 or mem.findScalar(u8, " \t([>{", line[i - 1]) != null)) {
            const start = i + 1;
            while (i + 1 < line.len) {
                const c = line[i + 1];
                if (c < 128 and !std.ascii.isAlphanumeric(c) and mem.findScalar(u8, "_-/", c) == null) break;
                i += 1;
            }
            if (i >= start) try tags.put(a, line[start .. i + 1], {});
        }
    }
}

test "frontmatter, heading, tasks, tags and wiki links" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const note = try parse(arena.allocator(), "fallback.md",
        \\---
        \\id: "id-1"
        \\title: "An \"idea\""
        \\date: 2026-12-28T21:13:00.000Z
        \\tags: [one, "two, three", 'four']
        \\---
        \\## Projects ##
        \\- [ ] Read [[id-2|notes]] #one
        \\  * [X] Try #quick-start. [[id-2]] [[other]]
    );
    try std.testing.expectEqualStrings("id-1", note.id);
    try std.testing.expectEqualStrings("An \"idea\"", note.title);
    try std.testing.expectEqualStrings("2026-12-28T21:13:00.000Z", note.date);
    try std.testing.expectEqualDeep(@as([]const Text, &.{ "one", "two, three", "four", "quick-start" }), note.tags);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"Projects"}), note.headings);
    try std.testing.expectEqualDeep(@as([]const Text, &.{ "id-2", "other" }), note.links);
    try std.testing.expectEqual(@as(usize, 2), note.tasks.len);
    try std.testing.expectEqualDeep(Task{ .line = 8, .done = false, .text = "Read [[id-2|notes]] #one" }, note.tasks[0]);
    try std.testing.expect(note.tasks[1].done);
}

test "CRLF, block tags and fallback metadata" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const note = try parse(arena.allocator(), "nested/note.md", "---\r\ntags:\r\n  - 'local'\r\n  - \"#other\"\r\n---\r\n1. [x] Done\r\n");
    try std.testing.expectEqualStrings("nested/note.md", note.id);
    try std.testing.expectEqualStrings(note.id, note.title);
    try std.testing.expectEqualStrings("", note.date);
    try std.testing.expectEqualStrings("1. [x] Done\r\n", note.body);
    try std.testing.expectEqualDeep(@as([]const Text, &.{ "local", "other" }), note.tags);
    try std.testing.expectEqualDeep(Task{ .line = 6, .done = true, .text = "Done" }, note.tasks[0]);
}

test "code and escaped markup do not generate metadata" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const note = try parse(arena.allocator(), "plain.md",
        \\---
        \\~~~~md
        \\# Example
        \\~~~
        \\- [ ] Ignore
        \\~~~~
        \\```zig
        \\[[skip]] #skip
        \\```
        \\Text #real `#example [[fake]]` \[[escaped]] https://url/#anchor
        \\+ [x] Actual
    );
    try std.testing.expectEqualDeep(@as([]const Text, &.{"real"}), note.tags);
    try std.testing.expectEqual(@as(usize, 0), note.links.len);
    try std.testing.expectEqual(@as(usize, 0), note.headings.len);
    try std.testing.expectEqual(@as(usize, 1), note.tasks.len);
    try std.testing.expectEqual(@as(usize, 11), note.tasks[0].line);
}

test "BOM and CRLF preserve Unicode metadata, body bytes and task line numbers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const body = "## C#\r\n- [ ] 研究 [[ 読書 |読む ]] #読書/資料\r\n[[読書]] #読書/資料";
    const note = try parse(arena.allocator(), "📚.md", "\xef\xbb\xbf---\r\nid: 論文\r\ntitle: 'L''été à 東京'\r\ntype: literature\r\n---\r\n" ++ body);
    try std.testing.expectEqualStrings("論文", note.id);
    try std.testing.expectEqualStrings("L'été à 東京", note.title);
    try std.testing.expectEqualStrings("literature", note.kind);
    try std.testing.expectEqualStrings(body, note.body);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"C#"}), note.headings);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"読書"}), note.links);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"読書/資料"}), note.tags);
    try std.testing.expectEqualDeep(@as([]const Task, &.{
        .{ .line = 7, .done = false, .text = "研究 [[ 読書 |読む ]] #読書/資料" },
    }), note.tasks);
}

test "an unfinished frontmatter block stays searchable and cannot change identity" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const raw = "---\nid: other\ntitle: Lost\ntype: daily\ntags: [ignore]\n## Work\n- [x] Read #actual";
    const note = try parse(arena.allocator(), "inbox/draft.md", raw);
    try std.testing.expectEqualStrings(raw, note.body);
    try std.testing.expectEqualStrings("inbox/draft.md", note.id);
    try std.testing.expectEqualStrings(note.id, note.title);
    try std.testing.expectEqualStrings("", note.kind);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"actual"}), note.tags);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"Work"}), note.headings);
    try std.testing.expectEqualDeep(@as([]const Task, &.{
        .{ .line = 7, .done = true, .text = "Read #actual" },
    }), note.tasks);
}

test "flow tags separate bare apostrophes from quoted fields with commas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const note = try parse(arena.allocator(), "reading.md",
        \\---
        \\tags: [O'Reilly, 'author''s, edition', "two \"words\", three", , #books, books]
        \\---
    );
    try std.testing.expectEqualDeep(@as([]const Text, &.{
        "O'Reilly", "author's, edition", "two \"words\", three", "books",
    }), note.tags);
}

test "fences close only with matching markers and keep example text searchable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const raw = "````md\r\n~~~~\r\n```\r\n```` extra\r\n# Hidden\r\n[[fake]] #fake\r\n" ++
        "- [x] Skip\r\n`````\r\n- [ ] Keep [[real]] #real\r\n~~~\r\n- [ ] Still code";
    const note = try parse(arena.allocator(), "examples.md", raw);
    try std.testing.expectEqualStrings(raw, note.body);
    try std.testing.expectEqual(@as(usize, 0), note.headings.len);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"real"}), note.links);
    try std.testing.expectEqualDeep(@as([]const Text, &.{"real"}), note.tags);
    try std.testing.expectEqualDeep(@as([]const Task, &.{
        .{ .line = 9, .done = false, .text = "Keep [[real]] #real" },
    }), note.tasks);
}

test "checkboxes require a list marker, valid state and whitespace before the label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const note = try parse(arena.allocator(), "tasks.md",
        \\[ ] Plain
        \\a. [x] Letter
        \\- [/] Partial
        \\- [x]Missing space
        \\1) [ ] Open
        \\  21. [X] Closed
        \\ * [ ]
    );
    try std.testing.expectEqualDeep(@as([]const Task, &.{
        .{ .line = 5, .done = false, .text = "Open" },
        .{ .line = 6, .done = true, .text = "Closed" },
        .{ .line = 7, .done = false, .text = "" },
    }), note.tasks);
}
