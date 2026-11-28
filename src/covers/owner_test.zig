const std = @import("std");
const chasen = @import("chasen");
const covers = @import("root.zig");
const cache = @import("cache.zig");

const AppMsg = union(enum) {
    cover: covers.Msg,
    pub const undelivered_policy = .plain;
};
const Controller = covers.Controller(AppMsg);
const a = std.testing.allocator;
const io = std.testing.io;

test "the twelfth stable frame starts one download; moving or an unsupported format invalidates it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var controller = try Controller.init(a, null);
    defer controller.deinit();
    var path: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &path);
    controller.directory = try a.dupe(u8, path[0..len]);
    var tc: chasen.testing.TestCtx(AppMsg) = undefined;
    tc.init(a, io);
    defer tc.deinit();

    const url = "https://cdn.example/image.png";
    try controller.sync(&tc.ctx, .{ .source = .hot, .game_id = 1, .url = url }, false);
    try controller.tick(&tc.ctx, 11);
    try std.testing.expectEqual(@as(usize, 0), tc.pendingTaskCount());
    try controller.sync(&tc.ctx, .{ .source = .hot, .game_id = 2, .url = url }, false);
    try controller.tick(&tc.ctx, 11);
    try std.testing.expectEqual(@as(usize, 0), tc.pendingTaskCount());
    try controller.tick(&tc.ctx, 1);
    try std.testing.expectEqual(@as(usize, 1), tc.pendingTaskCount());
    const generation = controller.generation;
    try controller.sync(&tc.ctx, .{ .source = .collection, .game_id = 2, .url = "https://cdn.example/image.webp" }, false);
    try controller.update(.{ .downloaded = .{ .generation = generation, .failure = null } }, &tc.ctx);
    try std.testing.expectEqualStrings("WebP not supported", controller.error_text);
    try std.testing.expect(!controller.needsFrames());
}

test "a cached cover bypasses debounce; a delayed stale handle survives a full unload queue" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var controller = try Controller.init(a, null);
    defer controller.deinit();
    var path: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &path);
    controller.directory = try a.dupe(u8, path[0..len]);
    const url = "https://cdn.example/preview.jpg";
    const file = try cache.filePath(a, controller.directory.?, url);
    defer a.free(file);
    try tmp.dir.writeFile(io, .{ .sub_path = std.fs.path.basename(file), .data = "cached fixture" });
    var tc: chasen.testing.TestCtx(AppMsg) = undefined;
    tc.init(a, io);
    defer tc.deinit();
    const candidate: covers.Candidate = .{ .source = .collection, .game_id = 1, .url = url };
    try controller.sync(&tc.ctx, candidate, true);
    var before = tc.requests.detachTerminalImageLoads();
    defer before.deinit();
    try std.testing.expect(before.next() == null);
    try controller.sync(&tc.ctx, candidate, false);
    var loads = tc.requests.detachTerminalImageLoads();
    defer loads.deinit();
    const load = loads.next().?;
    defer a.free(load.path);
    try std.testing.expectEqualStrings(file, load.path);
    try controller.sync(&tc.ctx, null, false);

    const stale: chasen.TerminalImageHandle = .{ .id = 91, .generation = 3 };
    while (true) tc.ctx.image().unload(.{ .id = 9, .generation = 1 }) catch break;
    try controller.update(load.loaded(load.request_id, stale).cover, &tc.ctx);
    try std.testing.expect(controller.handle == null);
    try std.testing.expect(controller.needsFrames());
    tc.discardPendingEffects();
    try controller.tick(&tc.ctx, 1);
    var retired = tc.requests.detachTerminalImageUnloads();
    defer retired.deinit();
    try std.testing.expectEqual(stale, retired.next().?);
    try std.testing.expect(retired.next() == null);
    try std.testing.expect(!controller.needsFrames());
}

test "only a current decoder failure evicts the cached bytes, and revisiting fetches again" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var controller = try Controller.init(a, null);
    defer controller.deinit();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &buf);
    controller.directory = try a.dupe(u8, buf[0..len]);
    var tc: chasen.testing.TestCtx(AppMsg) = undefined;
    tc.init(a, io);
    defer tc.deinit();
    const candidate: covers.Candidate = .{ .source = .detail, .game_id = 1, .url = "https://cdn.example/corrupt.jpg" };
    const file = try cache.filePath(a, controller.directory.?, candidate.url);
    defer a.free(file);
    try tmp.dir.writeFile(io, .{ .sub_path = std.fs.path.basename(file), .data = "corrupt file" });
    for ([_]chasen.TerminalImageLoadError{ .unsupported, .registry_full, .load_failed }) |reason| {
        try controller.sync(&tc.ctx, candidate, false);
        var loads = tc.requests.detachTerminalImageLoads();
        defer loads.deinit();
        const load = loads.next().?;
        defer a.free(load.path);
        // This notification was queued for another request.
        try controller.update(.{ .failed = .{ .request = .{ .id = load.request_id.id + 1 }, .reason = .load_failed } }, &tc.ctx);
        try std.testing.expect(cache.exists(io, file));
        try controller.update(load.failed(load.request_id, reason).cover, &tc.ctx);
        try std.testing.expectEqual(reason != .load_failed, cache.exists(io, file));
        try std.testing.expect(!controller.needsFrames());
        try controller.sync(&tc.ctx, null, false);
    }
    try controller.sync(&tc.ctx, candidate, false);
    try std.testing.expectEqual(@as(usize, 1), tc.pendingTaskCount());
}
