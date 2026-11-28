const std = @import("std");
const bgg = @import("bgg/root.zig");

/// Deliberately opt-in. Automated tests exercise the same gateway on loopback.
pub fn main(init: std.process.Init) !void {
    const token = for ([_][]const u8{ "BGG_TUI_API_TOKEN", "BGG_API_TOKEN" }) |key| {
        const raw = init.environ_map.get(key) orelse continue;
        const value = std.mem.trim(u8, raw, " \t\r\n");
        if (value.len != 0) break value;
    } else return error.MissingApiToken;
    const response = try bgg.fetch(init.arena.allocator(), init.io, token, .{ .detail = 13 });
    if (response.detail.game.id != 13 or response.detail.game.name.len == 0) return error.UnexpectedGame;
    try std.Io.File.stdout().writeStreamingAll(init.io, "BGG XML API check passed.\n");
}
