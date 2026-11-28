const std = @import("std");
const chasen = @import("chasen");
const config = @import("config.zig");
const App = @import("app.zig").App;
const version = @import("options").version;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--version")) {
            try std.Io.File.stdout().writeStreamingAll(init.io, version ++ "\n");
            return;
        }
    }
    var store = try config.Store.load(init.gpa, init.io, init.environ_map);
    defer store.deinit();
    var app = App.create(&store);
    app.env = init.environ_map;
    try chasen.runWith(.{
        .runtime = .{ .allocator = init.gpa, .io = init.io },
        .terminal = .{ .env_map = init.environ_map, .image_path_loader = @import("chasen_graphics_chasen").decodedImagePathLoader },
    }, app);
}

test {
    _ = @import("shell_test.zig");
    _ = @import("app.zig");
    _ = @import("bgg/root.zig");
    _ = @import("config.zig");
    _ = @import("pages/entry.zig");
    _ = @import("shell/display.zig");
}
