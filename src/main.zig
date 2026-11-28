const std = @import("std");
const chasen = @import("chasen");
const config = @import("config.zig");
const App = @import("app.zig").App;
const version = @import("options").version;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--version")) {
            var buffer: [128]u8 = undefined;
            var writer = std.Io.File.Writer.init(.stdout(), init.io, &buffer);
            try writer.interface.print("{s}\n", .{version});
            try writer.interface.flush();
            return;
        }
    }
    var store = try config.Store.load(init.gpa, init.io, init.environ_map);
    defer store.deinit();
    try chasen.run(init, App.create(&store));
}

test {
    _ = @import("shell_test.zig");
    _ = @import("app.zig");
    _ = @import("bgg/root.zig");
    _ = @import("config.zig");
    _ = @import("pages/entry.zig");
    _ = @import("shell/display.zig");
}
