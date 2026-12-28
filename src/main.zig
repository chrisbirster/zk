pub fn main(init: @import("std").process.Init) !u8 {
    return @import("zk").run(init);
}
