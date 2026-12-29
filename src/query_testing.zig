//! Exercise read commands with the real schema and Thrawn options, without a
//! subprocess or user vault. The next invocation reuses the output buffer.
const std = @import("std");
const th = @import("thrawn");
const Db = @import("sqlite.zig").Db;
const root = &@import("root.zig").command;
const Text = []const u8;

pub const Fixture = struct {
    db: Db,
    buffer: [4096]u8 = undefined,

    pub fn init(seed: [:0]const u8) !Fixture {
        const db = try Db.open(":memory:", false);
        errdefer db.close();
        try db.exec("PRAGMA foreign_keys=ON;");
        try db.exec(@embedFile("schema.sql"));
        try db.exec(seed);
        return .{ .db = db };
    }

    pub fn invoke(self: *Fixture, handler: Handler, argv: []const Text) !Text {
        const command = root.findChild(argv[0]) orelse return error.UnknownCommand;
        var parsed = try th.options.parse(std.testing.allocator, command.options, argv[1..]);
        defer parsed.deinit();
        if (!command.args.valid(parsed.positionals.len)) return error.InvalidArguments;
        var writer = std.Io.Writer.fixed(&self.buffer);
        var context: th.Context = .{
            .allocator = std.testing.allocator,
            .root = root,
            .command = command,
            .command_path = &.{ root, command },
            .args = parsed.positionals,
            .options = parsed.values,
            .stdout = &writer,
            .stderr = &writer,
        };
        try handler(&context, self.db);
        return writer.buffered();
    }

    const Handler = *const fn (*th.Context, Db) anyerror!void;
};
