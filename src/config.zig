//! User settings live outside the vault. An imported note can never select
//! which editor is launched.
const std = @import("std");
const th = @import("thrawn");
const Kind = @import("templates.zig").Kind;
const Init = std.process.Init;
const Text = []const u8;
const Dir = std.Io.Dir;

const File = struct {
    vault: ?Text = null,
    editor: ?Text = null,
    default_type: ?Kind = null,
};

pub const Settings = struct {
    path: Text,
    vault: Text,
    editor: Text,
    default_type: ?Kind,
};

fn usable(value: ?Text) ?Text {
    const s = value orelse return null;
    return if (std.mem.trim(u8, s, " \t\r\n").len == 0) null else s;
}

fn configPath(init: Init) !Text {
    const a = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return error.MissingHome;
    const dir = usable(init.environ_map.get("XDG_CONFIG_HOME")) orelse try std.fs.path.join(a, &.{ home, ".config" });
    const path = usable(init.environ_map.get("ZK_CONFIG")) orelse try std.fs.path.join(a, &.{ dir, "zk", "config.json" });
    if (!std.fs.path.isAbsolute(path)) return error.ExpectedAbsoluteConfigPath;
    return path;
}

pub fn load(init: Init) !Settings {
    const a = init.arena.allocator();
    const env = init.environ_map;
    const home = env.get("HOME") orelse return error.MissingHome;
    const path = try configPath(init);
    const raw: ?Text = Dir.cwd().readFileAlloc(init.io, path, a, .limited(65536)) catch |err| switch (err) {
        error.FileNotFound => if (usable(env.get("ZK_CONFIG")) != null) return error.MissingConfigFile else null,
        else => return err,
    };
    const settings = if (raw) |data| try std.json.parseFromSliceLeaky(File, a, data, .{}) else File{};
    const selected = env.get("ZK_VAULT") orelse settings.vault orelse "~/nv";
    const vault = if (std.mem.startsWith(u8, selected, "~/")) try std.fs.path.join(a, &.{ home, selected[2..] }) else selected;
    if (!std.fs.path.isAbsolute(vault) or std.mem.findScalar(u8, vault, 0) != null) return error.ExpectedAbsoluteVaultPath;
    const editor = usable(env.get("VISUAL")) orelse usable(env.get("EDITOR")) orelse usable(settings.editor) orelse "vi";
    return .{ .path = path, .vault = vault, .editor = editor, .default_type = settings.default_type };
}

pub fn show(ctx: *th.Context, init: Init) !void {
    if (!ctx.hasOption("init")) return ctx.print("{f}\n", .{std.json.fmt(try load(init), .{})});
    const path = try configPath(init);
    const cwd = Dir.cwd();
    _ = try cwd.createDirPathStatus(init.io, std.fs.path.dirname(path) orelse return error.InvalidConfigPath, .fromMode(0o700));
    const file = try cwd.createFile(init.io, path, .{ .exclusive = true, .permissions = .fromMode(0o600) });
    defer file.close(init.io);
    file.writeStreamingAll(init.io,
        \\{
        \\  "vault": "~/nv",
        \\  "editor": "vi",
        \\  "default_type": null
        \\}
        \\
    ) catch |err| {
        cwd.deleteFile(init.io, path) catch {};
        return err;
    };
    try ctx.print("{s}\n", .{path});
}
