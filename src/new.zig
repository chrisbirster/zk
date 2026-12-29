const std = @import("std");
const Kind = @import("templates.zig").Kind;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn create(io: Io, allocator: Allocator, vault: []const u8, title: ?[]const u8, tags: ?[]const u8, kind: ?Kind) ![]const u8 {
    const now = Io.Clock.real.now(io).toMilliseconds();
    if (now < 0) return error.InvalidClock;
    return createAt(io, allocator, vault, title, tags, kind, @intCast(now));
}

fn createAt(io: Io, allocator: Allocator, vault: []const u8, title: ?[]const u8, tags: ?[]const u8, kind: ?Kind, start_ms: u64) ![]const u8 {
    if (!std.unicode.utf8ValidateSlice(title orelse "") or !std.unicode.utf8ValidateSlice(tags orelse ""))
        return error.InvalidUtf8;

    var id: [16]u8 = undefined;
    try io.randomSecure(&id);
    // Concurrent writers can observe the same clock tick. Reserve the first
    // available millisecond with O_EXCL, even when the existing path is a link.
    const cwd = Io.Dir.cwd();
    for (0..1000) |offset| {
        const ms = start_ms + offset;
        const epoch: std.time.epoch.EpochSeconds = .{ .secs = ms / 1000 };
        const year = epoch.getEpochDay().calculateYearDay();
        const day = year.calculateMonthDay();
        const time = epoch.getDaySeconds();
        const parts = .{
            year.year,              day.month.numeric(),       day.day_index + 1,
            time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute(),
            ms % 1000,
        };
        var name_buf: [23]u8 = undefined;
        const name = try std.mem.print(&name_buf, "{d:0>4}{d:0>2}{d:0>2}T{d:0>2}{d:0>2}{d:0>2}.{d:0>3}Z.md", parts);
        var date_buf: [24]u8 = undefined;
        const date = try std.mem.print(&date_buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", parts);

        const path = try std.fs.path.join(allocator, &.{ vault, name });
        errdefer allocator.free(path);
        const file = cwd.createFile(io, path, .{ .exclusive = true, .permissions = .fromMode(0o600) }) catch |err| {
            if (err != error.PathAlreadyExists) return err;
            allocator.free(path);
            continue;
        };
        defer file.close(io);
        errdefer cwd.deleteFile(io, path) catch {};

        var buffer: [1024]u8 = undefined;
        var out = file.writer(io, &buffer);
        const w = &out.interface;
        try w.print("---\nid: \"{x}\"\ntitle: {f}\ndate: \"{s}\"\ntags: [", .{ id, std.json.fmt(title orelse name, .{}), date });
        var items = std.mem.splitScalar(u8, tags orelse "", ',');
        var separator: []const u8 = "";
        while (items.next()) |item| {
            const tag = std.mem.trim(u8, item, " \t\r\n");
            if (tag.len == 0) continue;
            try w.print("{s}{f}", .{ separator, std.json.fmt(tag, .{}) });
            separator = ", ";
        }
        try w.writeAll("]\n");
        if (kind) |k| try w.print("type: {s}\n", .{@tagName(k)});
        try w.writeAll("---\n\n");
        if (kind) |k| try w.writeAll(k.body());
        try w.flush();
        return path;
    }
    return error.PathAlreadyExists;
}

// Parse options such as "code --wait" without passing the path through a shell.
fn editorArgs(arena: Allocator, command: []const u8, path: []const u8) ![]const []const u8 {
    var words = try std.process.Args.IteratorGeneral(.{ .single_quotes = true }).init(arena, command);
    var args: std.ArrayList([]const u8) = .empty;
    while (words.next()) |word| try args.append(arena, word);
    if (args.items.len == 0 or args.items[0].len == 0) return error.InvalidEditor;
    try args.append(arena, path);
    return args.items;
}

pub fn edit(init: std.process.Init, path: []const u8) !void {
    const settings = try @import("config.zig").load(init);
    const command = settings.editor;
    const argv = try editorArgs(init.arena.allocator(), command, path);
    var child = try std.process.spawn(init.io, .{ .argv = argv });
    defer child.kill(init.io);
    if (!(try child.wait(init.io)).success()) return error.EditorFailed;
}

test "new uses UTC, private permissions and unique IDs without overwriting a concurrent note" {
    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const vault = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(vault);
    const ms = 1_798_492_380_000;
    const first = try createAt(io, a, vault, null, null, null, ms);
    defer a.free(first);
    const second = try createAt(io, a, vault, "A: \"title\"\n---", "cloud, , AWS, a\"b", null, ms);
    defer a.free(second);
    try std.testing.expectEqualStrings("20261228T211300.000Z.md", std.fs.path.basename(first));
    try std.testing.expectEqualStrings("20261228T211300.001Z.md", std.fs.path.basename(second));
    const cwd = Io.Dir.cwd();
    const stat = try cwd.statFile(io, first, .{});
    try std.testing.expectEqual(0o600, stat.permissions.toMode() & 0o777);
    const one = try cwd.readFileAlloc(io, first, a, .limited(4096));
    defer a.free(one);
    const two = try cwd.readFileAlloc(io, second, a, .limited(4096));
    defer a.free(two);
    const prefix = "---\nid: \"";
    for ([_][]const u8{ one, two }) |body| {
        try std.testing.expect(std.mem.startsWith(u8, body, prefix));
        const id, const rest = std.mem.cutScalar(u8, body[prefix.len..], '"') orelse return error.MissingId;
        try std.testing.expectEqual(32, id.len);
        for (id) |digit| try std.testing.expect(std.ascii.isHex(digit));
        try std.testing.expect(std.mem.startsWith(u8, rest, "\ntitle: "));
    }
    try std.testing.expect(!std.mem.eql(u8, one[prefix.len..][0..32], two[prefix.len..][0..32]));
    try std.testing.expect(std.mem.endsWith(u8, one, "\ntitle: \"20261228T211300.000Z.md\"\ndate: \"2026-12-28T21:13:00.000Z\"\ntags: []\n---\n\n"));
    try std.testing.expect(std.mem.endsWith(u8, two, "\ntitle: \"A: \\\"title\\\"\\n---\"\ndate: \"2026-12-28T21:13:00.001Z\"\ntags: [\"cloud\", \"AWS\", \"a\\\"b\"]\n---\n\n"));
}

test "editor options and quoted executable leave note path as one literal argument" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const path = "/tmp/my vault/$(literal).md";
    const args = try editorArgs(arena.allocator(), "'/some editor' --wait", path);
    try std.testing.expectEqual(3, args.len);
    try std.testing.expectEqualStrings("/some editor", args[0]);
    try std.testing.expectEqualStrings("--wait", args[1]);
    try std.testing.expectEqualStrings(path, args[2]);
}

test "every template round trips Unicode, multiline titles and escaped tags through the Markdown reader" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vault = try tmp.dir.realPathFileAlloc(io, ".", a);
    const title = "雪 ❄️ \"C:\\temp\"\n---\n- [x] [[fake]] #fake";
    const tags = "研发, O'Reilly, , \"quotes\", path\\file, \t#cloud/aws";
    for (std.meta.tags(Kind), 0..) |kind, offset| {
        const path = try createAt(io, a, vault, title, tags, kind, 1_709_164_800_000 + offset);
        const raw = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4096));
        const note = try @import("note.zig").parse(a, std.fs.path.basename(path), raw);
        try std.testing.expectEqualStrings(title, note.title);
        try std.testing.expectEqualStrings(@tagName(kind), note.kind);
        try std.testing.expect(std.mem.startsWith(u8, note.date, "2024-02-29T00:00:00."));
        try std.testing.expectEqualDeep(@as([]const []const u8, &.{
            "研发",
            "O'Reilly",
            "\"quotes\"",
            "path\\file",
            "cloud/aws",
        }), note.tags);
        try std.testing.expectEqualStrings(try std.mem.concat(a, u8, &.{ "\n", kind.body() }), note.body);
        try std.testing.expectEqual(@as(usize, 0), note.links.len);
        try std.testing.expectEqual(@as(usize, 0), note.tasks.len);
    }
}

test "a symlink collision on New Year's Eve advances both filename and date without touching its target" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const a = std.testing.allocator;
    const vault = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(vault);
    const reserved = "20261231T235959.999Z.md";
    try tmp.dir.writeFile(io, .{ .sub_path = "other.md", .data = "keep me" });
    try tmp.dir.symLink(io, "other.md", reserved, .{});
    const created = try createAt(io, a, vault, null, null, null, 1_798_761_599_999);
    defer a.free(created);
    try std.testing.expectEqualStrings("20270101T000000.000Z.md", std.fs.path.basename(created));
    const raw = try Io.Dir.cwd().readFileAlloc(io, created, a, .limited(4096));
    defer a.free(raw);
    try std.testing.expect(std.mem.find(u8, raw, "date: \"2027-01-01T00:00:00.000Z\"") != null);
    var link: [64]u8 = undefined;
    try std.testing.expectEqualStrings("other.md", link[0..try tmp.dir.readLink(io, reserved, &link)]);
    const target = try tmp.dir.readFileAlloc(io, "other.md", a, .limited(64));
    defer a.free(target);
    try std.testing.expectEqualStrings("keep me", target);
}

test "malformed UTF-8 in title or tags cannot leave a partial note behind" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const a = std.testing.allocator;
    const vault = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(vault);
    try std.testing.expectError(error.InvalidUtf8, createAt(io, a, vault, "bad\xff", null, null, 0));
    try std.testing.expectError(error.InvalidUtf8, createAt(io, a, vault, null, "a,\xc3", .daily, 0));
    var entries = tmp.dir.iterate();
    try std.testing.expect(try entries.next(io) == null);
}
