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
const Action = enum {
    doctor,
    new,
    index,
    search,
    tasks,
    open,
    show,
    link,
    links,
    backlinks,
    orphans,
    broken,
    random,
    related,
    graph,
    stats,
    tags,
    subjects,
    recent,
    review,
    suggest,
    backup,
    restore,
    import,
    @"export",
    config,
    git,
    completion,
    version,
};
const version = "0.1.0";
const no_args: th.arguments.Rules = .{ .exact = 0 };
const id_arg: th.arguments.Rules = .{ .positionals = &.{.{ .name = "id" }} };
const dir_arg: th.arguments.Rules = .{ .positionals = &.{.{ .name = "directory" }} };
const list = &[_]th.options.Option{json};
const limited = &[_]th.options.Option{
    .{ .long = "limit", .kind = .value, .summary = "Maximum results (default 10)" }, json,
};
const config_file = @import("config.zig");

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
        .version = version,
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
                    .{ .long = "type", .kind = .value, .summary = "Template (fleeting, literature, permanent, structure, daily)" },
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
                    .{ .long = "type", .kind = .value, .summary = "Match the note type" },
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
            &.{ .name = "open", .summary = "Open a note in your editor", .args = id_arg, .handler = Adapter.run },
            &.{ .name = "show", .summary = "Print a Markdown note", .args = id_arg, .handler = Adapter.run },
            &.{ .name = "link", .summary = "Append a wiki link from one note to another", .args = .{ .positionals = &.{ .{ .name = "from" }, .{ .name = "to" } } }, .handler = Adapter.run },
            &.{ .name = "links", .summary = "List outgoing links", .args = id_arg, .options = list, .handler = Adapter.run },
            &.{ .name = "backlinks", .summary = "List incoming links", .args = id_arg, .options = list, .handler = Adapter.run },
            &.{ .name = "orphans", .summary = "Find notes without connections", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "broken", .summary = "List references to missing IDs", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "random", .summary = "Pick a random note", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "related", .summary = "Find related notes", .args = id_arg, .options = limited, .handler = Adapter.run },
            &.{ .name = "suggest", .summary = "Suggest new links and tags", .args = id_arg, .options = limited, .handler = Adapter.run },
            &.{ .name = "graph", .summary = "Write the link graph as Graphviz DOT or JSON", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "stats", .summary = "Summarize the vault", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "tags", .summary = "Count notes per tag", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "subjects", .summary = "Count notes per heading", .args = no_args, .options = list, .handler = Adapter.run },
            &.{ .name = "recent", .summary = "List notes by newest date", .args = no_args, .options = limited, .handler = Adapter.run },
            &.{ .name = "review", .summary = "Resurface a rotating selection of notes", .args = no_args, .options = limited, .handler = Adapter.run },
            &.{ .name = "backup", .summary = "Save notes and attachments with a checksum manifest", .args = dir_arg, .handler = Adapter.run },
            &.{ .name = "restore", .summary = "Restore a verified backup to an empty vault", .args = dir_arg, .handler = Adapter.run },
            &.{ .name = "import", .summary = "Import Markdown without overwriting notes", .args = dir_arg, .handler = Adapter.run },
            &.{ .name = "export", .summary = "Copy Markdown to a new or empty directory", .args = dir_arg, .handler = Adapter.run },
            &.{ .name = "config", .summary = "Show effective settings", .args = no_args, .options = &.{.{ .long = "init", .summary = "Create a starter configuration file" }}, .handler = Adapter.run },
            &.{ .name = "git", .summary = "Manage local note history (init, status, commit, log)", .args = .{ .positionals = &.{.{ .name = "action" }} }, .options = &.{.{ .long = "message", .short = 'm', .kind = .value, .summary = "Commit message" }}, .handler = Adapter.run },
            &.{ .name = "completion", .summary = "Print a Bash, Zsh or Fish completion script", .args = .{ .positionals = &.{.{ .name = "shell" }} }, .handler = Adapter.run },
            &.{ .name = "version", .summary = "Print the zk version", .args = no_args, .aliases = &.{"--version"}, .handler = Adapter.run },
        },
    };
}

fn identity(init: *Init) Init {
    return init.*;
}

pub const command = mount(Init, identity);

pub fn run(init: Init) !u8 {
    var state = init;
    return runWithOptions(init, &command, .{ .state = &state, .resolve = .{ .help_tokens = .{ .command = null } } });
}

/// Honor the current file offset when several commands share a redirect.
/// Use the same Thrawn parser, command tree and handlers for embedded hosts.
pub fn runWithOptions(init: Init, tree: *const th.Command, options: th.RunOptions) !u8 {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    var out: [4096]u8 = undefined;
    var err: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out);
    var stderr = std.Io.File.stderr().writerStreaming(init.io, &err);
    const code = try th.runArgsWithOptions(arena, tree, if (argv.len > 1) argv[1..] else &.{}, &stdout.interface, &stderr.interface, options);
    try stdout.interface.flush();
    try stderr.interface.flush();
    return code;
}

fn execute(ctx: *th.Context, init: Init, action: Action) !void {
    const io = init.io;
    const a = init.arena.allocator();
    switch (action) {
        .version => return ctx.print("zk {s}\n", .{version}),
        .completion => return @import("completion.zig").write(ctx),
        .config => return config_file.show(ctx, init),
        else => {},
    }
    const settings = config_file.load(init) catch |err| {
        try ctx.printError("Check your zk configuration and vault path.\n", .{});
        return err;
    };
    const home = init.environ_map.get("HOME") orelse return error.MissingHome;
    const vault = settings.vault;
    switch (action) {
        .backup, .restore, .import, .@"export" => return @import("transfer.zig").run(ctx, init, vault),
        .git => return @import("git.zig").run(ctx, init, vault),
        else => {},
    }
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
        const kind = if (ctx.optionValue("type")) |t| try @import("templates.zig").Kind.parse(t) else settings.default_type;
        const created = try notes.create(io, a, vault, ctx.optionValue("title"), ctx.optionValue("tags"), kind);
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
    const changed = if (inspect) 0 else try index.sync(ctx, db, io, vault, fix or ctx.hasOption("rebuild"));
    switch (action) {
        .doctor => {
            index.check(db) catch |err| {
                if (err == error.InconsistentIndex) try ctx.printError("Index entries disagree. Run zk index --rebuild.\n", .{});
                return err;
            };
            // A read-only doctor checks current Markdown even if the disk
            // index predates the last edit. Never update the vault on inspection.
            const live = if (inspect) try Db.open(":memory:", false) else db;
            defer if (inspect) live.close();
            if (inspect) _ = try index.sync(ctx, live, io, vault, false);
            const broken = try live.scalar("SELECT count(*) FROM links l WHERE NOT EXISTS(SELECT 1 FROM notes n WHERE n.id=l.target)");
            if (broken != 0) try ctx.printError("Warning: {d} broken link(s). Run zk broken to list them.\n", .{broken});
            try ctx.print("Vault and SQLite FTS5 index ready ({d} notes).\n", .{try live.scalar("SELECT COUNT(*) FROM notes")});
        },
        .index => try index.report(ctx, db, changed),
        .tasks => try index.tasks(ctx, db),
        .search => try @import("search.zig").search(ctx, db),
        .open, .show, .link, .links, .backlinks, .broken, .orphans, .random => try @import("navigation.zig").run(ctx, init, db, vault),
        .graph, .related, .suggest, .tags, .subjects, .recent, .review, .stats => try @import("discovery.zig").run(ctx, init, db, vault),
        .new, .config, .completion, .git, .backup, .restore, .import, .@"export", .version => unreachable,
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
    _ = @import("index_test.zig");
    try th.validation.validate(&command);
}
