// Run "zig build toolbox -- zk search aws" or invoke cb via a symlink named zk.
const std = @import("std");
const zk = @import("zk");

const Host = struct {
    init: std.process.Init,

    fn getInit(self: *Host) std.process.Init {
        return self.init;
    }
};

const branch = zk.mount(Host, Host.getInit);
const root: zk.th.Command = .{
    .name = "cb",
    .summary = "Example personal toolbox",
    .children = &.{&branch},
};

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const direct = args.len > 0 and std.mem.eql(u8, std.fs.path.basename(args[0]), "zk");
    var host = Host{ .init = init };
    return zk.th.runWithOptions(init, if (direct) &branch else &root, .{
        .state = &host,
        .resolve = .{ .help_tokens = .{ .command = null } },
    });
}
