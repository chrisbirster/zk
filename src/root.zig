//! Standalone CLI and reusable Thrawn command tree.
const std = @import("std");
pub const th = @import("thrawn");
const index = @import("index.zig");
const notes = @import("new.zig");
const Db = @import("sqlite.zig").Db;
const Text = []const u8;
const Init = std.process.Init;
const Dir = std.Io.Dir;

const json: th.options.Option = .{ .long = "json", .summary = "Print JSON Lines" };
const Action = enum { doctor, new, index, search, tasks };

/// Mount this tree in a host that owns its own Thrawn state. The adapter
/// returns only the process services needed by the note commands.
pub fn mount(comptime State: type, comptime getInit: fn (*State) Init) th.Command {
    const Adapter = struct {
        fn run(ctx: *th.Context) !void {
            const state = ctx.state(State) orelse return error.MissingAppState;
            const action = std.meta.stringToEnum(Action, ctx.command.name) orelse return error.UnknownAction;
            try execute(ctx, getInit(state), action);
        }
    };
    return .{
        .name = "zk",
        .summary = "Local Markdown notes, search and tasks",
        .children = &.{
            &.{
                .name = "doctor",
                .summary = "Check installation, vault access and SQLite health",
                .options = &.{.{ .long = "fix", .summary = "Create the vault and synchronize its index" }},
                .args = .{ .exact = 0 },
                .handler = Adapter.run,
            },
            &.{
                .name = "new",
                .summary = "Create a timestamped Markdown note",
                .options = &.{
                    .{ .long = "title", .kind = .value, .summary = "Set the note title" },
                    .{ .long = "tags", .kind = .value, .summary = "Comma-separated tags" },
                    .{ .long = "no-edit", .summary = "Only print the path, without opening an editor" },
                },
                .args = .{ .exact = 0 },
                .handler = Adapter.run,
            },
            &.{
                .name = "search",
                .summary = "Find notes by words, date, tags, ID or backlinks",
                .args = .{ .positionals = &.{.{ .name = "terms", .required = false, .variadic = true }} },
                .options = &.{
                    .{ .long = "key", .kind = .value, .repeatable = true, .summary = "Require a keyword or phrase" },
                    .{ .long = "keys", .kind = .value, .repeatable = true, .summary = "Require all comma-separated terms" },
                    .{ .long = "tag", .kind = .value, .repeatable = true, .summary = "Require all comma-separated tags" },
                    .{ .long = "tags", .kind = .value, .repeatable = true, .summary = "Alias for --tag" },
                    .{ .long = "month", .kind = .value, .summary = "Month name or number" },
                    .{ .long = "year", .kind = .value, .summary = "Four-digit year" },
                    .{ .long = "id", .kind = .value, .summary = "Look up a permanent note ID" },
                    .{ .long = "backlinks", .requires = &.{"id"}, .summary = "List notes linking to --id" },
                    json,
                },
                .handler = Adapter.run,
            },
            &.{
                .name = "index",
                .summary = "Synchronize the index and list tags and subjects",
                .options = &.{
                    .{ .long = "rebuild", .summary = "Reparse all notes" },
                    .{ .long = "stats", .summary = "Show counts only" },
                    json,
                },
                .args = .{ .exact = 0 },
                .handler = Adapter.run,
            },
            &.{
                .name = "tasks",
                .summary = "List Markdown checkboxes with source locations",
                .options = &.{
                    .{ .long = "open", .exclusive_group = "status", .summary = "Unfinished tasks" },
                    .{ .long = "done", .exclusive_group = "status", .summary = "Completed tasks" },
                    json,
                },
                .args = .{ .exact = 0 },
                .handler = Adapter.run,
            },
        },
    };
}

fn identity(init: *Init) Init {
    return init.*;
}

pub const command = mount(Init, identity);

pub fn run(init: Init) !u8 {
    var state = init;
    return th.runWithOptions(init, &command, .{ .state = &state, .resolve = .{ .help_tokens = .{ .command = null } } });
}

fn execute(ctx: *th.Context, init: Init, action: Action) !void {
    const io = init.io;
    const a = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return error.MissingHome;
    const vault = init.environ_map.get("ZK_VAULT") orelse try std.fs.path.join(a, &.{ home, "nv" });
    if (!std.fs.path.isAbsolute(vault)) return error.ExpectedAbsoluteVaultPath;
    const cache = try std.fs.path.join(a, &.{ vault, ".zk" });
    const path = try std.fs.path.joinZ(a, &.{ cache, "index.sqlite" });
    const cwd = Dir.cwd();
    const fix = action == .doctor and ctx.hasOption("fix");
    if (action == .doctor) {
        try ctx.print("Vault  {s}\nIndex  {s}\n", .{ vault, path });
        try installation(ctx, init, home);
    }
    if (fix or action == .new) _ = try cwd.createDirPathStatus(io, vault, .fromMode(0o700));
    cwd.access(io, vault, .{ .read = true, .write = true, .execute = true }) catch |err| {
        try ctx.printError("Cannot access {s}. To create it, run zk doctor --fix.\n", .{vault});
        return err;
    };
    if (action == .new) {
        const created = try notes.create(io, a, vault, ctx.optionValue("title"), ctx.optionValue("tags"));
        try ctx.print("{s}\n", .{created});
        try ctx.stdout.flush();
        if (!ctx.hasOption("no-edit") and try std.Io.File.stdin().isTty(io) and try std.Io.File.stdout().isTty(io))
            try notes.edit(init, created);
        return;
    }
    const inspect = action == .doctor and !fix;
    if (!inspect) cwd.createDir(io, cache, .fromMode(0o700)) catch |err| {
        if (err != error.PathAlreadyExists) return err;
    };
    if (inspect) cwd.access(io, path, .{ .read = true, .write = true }) catch |err| {
        try ctx.printError("Index unavailable. Run zk doctor --fix to initialize it.\n", .{});
        return err;
    };
    const cache_dir = try cwd.openDir(io, cache, .{ .follow_symlinks = false });
    defer cache_dir.close(io);
    try cache_dir.access(io, ".", .{ .read = true, .write = true, .execute = true });
    // macOS TMPDIR and user vaults may contain symlinked ancestors. Keep
    // SQLite's NOFOLLOW protection on the database and the cache itself.
    const real_cache = try cache_dir.realPathFileAlloc(io, ".", a);
    const db_path = try std.fs.path.joinZ(a, &.{ real_cache, "index.sqlite" });
    const db = try Db.open(db_path, inspect);
    defer db.close();
    errdefer if (!std.mem.eql(u8, db.message(), "not an error")) {
        ctx.printError("SQLite: {s}\n", .{db.message()}) catch {};
    };
    const changed = if (inspect) 0 else try index.sync(ctx, db, io, vault, ctx.hasOption("rebuild"));
    switch (action) {
        .doctor => {
            try index.check(db);
            try ctx.print("Vault and SQLite FTS5 index ready ({d} notes).\n", .{try db.scalar("SELECT COUNT(*) FROM notes")});
        },
        .index => try index.report(ctx, db, changed),
        .tasks => try index.tasks(ctx, db),
        .search => try @import("search.zig").search(ctx, db),
        .new => unreachable,
    }
}

fn installation(ctx: *th.Context, init: Init, home: Text) !void {
    const a = init.arena.allocator();
    const expected = try std.fs.path.join(a, &.{ home, ".local", "bin", "zk" });
    const args = try init.minimal.args.toSlice(a);
    const name = if (args.len != 0) std.fs.path.basename(args[0]) else "zk";
    try ctx.print("Host   {s} ({s})\n", .{ name, @tagName(@import("builtin").os.tag) });
    var dirs = std.mem.splitScalar(u8, init.environ_map.get("PATH") orelse "", ':');
    while (dirs.next()) |dir| {
        const bin = try std.fs.path.join(a, &.{ if (dir.len == 0) "." else dir, "zk" });
        Dir.cwd().access(init.io, bin, .{ .execute = true }) catch continue;
        if (!std.mem.eql(u8, bin, expected)) {
            try ctx.printError("Warning: PATH selects {s} ahead of {s}.\n", .{ bin, expected });
        } else try ctx.print("Binary {s}\n", .{bin});
        return;
    }
    try ctx.printError("Warning: zk is missing from PATH. Expected {s}.\n", .{expected});
}

test {
    _ = @import("note.zig");
    _ = @import("search.zig");
    _ = @import("new.zig");
    try th.validation.validate(&command);
}
