const std = @import("std");
const chasen = @import("chasen");
const Store = @import("config.zig").Store;
const App = @import("app.zig").App;
const Screen = @FieldType(App, "screen");

test "first launch accepts a pasted token without treating its question mark as help" {
    var store = Store.defaults(std.testing.allocator);
    defer store.deinit();
    var ctx: chasen.testing.TestCtx(App.Msg) = undefined;
    ctx.init(std.testing.allocator, std.testing.io);
    defer ctx.deinit();
    var app = App.create(&store);
    try app.init(&ctx.ctx);
    defer app.deinit(.{ .allocator = std.testing.allocator, .io = std.testing.io });
    const paste = app.handleEvent(.{ .paste = "draft?token" }).?;
    try app.update(paste, &ctx.ctx);
    try app.update(app.handleEvent(.{ .key_press = .{ .codepoint = chasen.Key.enter } }).?, &ctx.ctx);
    try std.testing.expectEqualStrings("draft?token", store.token);
    try std.testing.expectEqual(Screen.menu, app.screen);
    try app.update(app.handleEvent(.{ .key_press = .{ .codepoint = '?' } }).?, &ctx.ctx);
    try std.testing.expect(app.help);
}

test "a search finishing behind the menu keeps its results without navigating" {
    const a = std.testing.allocator;
    var store = Store.defaults(a);
    defer store.deinit();
    try store.setToken("fixture");
    var tc: chasen.testing.TestCtx(App.Msg) = undefined;
    tc.init(a, std.testing.io);
    defer tc.deinit();
    var app = App.create(&store);
    try app.init(&tc.ctx);
    defer app.deinit(.{ .allocator = a, .io = std.testing.io });
    for ([_]chasen.Event{
        .{ .key_press = .{ .codepoint = '/' } },
        .{ .paste = "猫" },
        .{ .key_press = .{ .codepoint = chasen.Key.enter } },
        .{ .key_press = .{ .codepoint = 'm' } },
    }) |event| try app.update(app.handleEvent(event).?, &tc.ctx);
    try std.testing.expectEqual(Screen.menu, app.screen);
    const page = &app.library.?.search;
    try app.update(.{ .reply = .{
        .generation = page.pending.generation,
        .kind = .search,
        .data = .{ .search = &.{.{ .id = 75, .name = "猫の島" }} },
        .arena = .init(a),
    } }, &tc.ctx);
    try std.testing.expectEqual(Screen.menu, app.screen);
    try std.testing.expectEqual(@as(u32, 75), page.list.current().?.id);
}

test "opening a sorted and filtered game returns to the same search selection" {
    const a = std.testing.allocator;
    var store = Store.defaults(a);
    defer store.deinit();
    try store.setToken("fixture");
    var tc: chasen.testing.TestCtx(App.Msg) = undefined;
    tc.init(a, std.testing.io);
    defer tc.deinit();
    var app = App.create(&store);
    try app.init(&tc.ctx);
    defer app.deinit(.{ .allocator = a, .io = std.testing.io });
    try send(&app, &tc, '/');
    try app.update(.{ .input = .{ .paste = "game" } }, &tc.ctx);
    try send(&app, &tc, chasen.Key.enter);
    const page = &app.library.?.search;
    try app.update(.{ .reply = .{ .generation = page.pending.generation, .kind = .search, .arena = .init(a), .data = .{ .search = &.{
        .{ .id = 24, .name = "Zulu" }, .{ .id = 17, .name = "Alpha Beta" }, .{ .id = 19, .name = "Alpha Echo" },
    } } } }, &tc.ctx);
    try send(&app, &tc, 's');
    try send(&app, &tc, '/');
    try app.update(.{ .input = .{ .paste = "alpha" } }, &tc.ctx);
    try send(&app, &tc, chasen.Key.down);
    try send(&app, &tc, chasen.Key.enter);
    try std.testing.expectEqual(Screen.reader, app.screen);
    try std.testing.expectEqual(@as(u32, 19), app.reader.?.detail.id);
    const detail = &app.reader.?.detail;
    try app.update(.{ .reply = .{ .kind = .detail, .generation = detail.generation, .arena = .init(a), .data = .{ .detail = .{ .game = .{ .id = 19, .name = "Alpha Echo" } } } } }, &tc.ctx);
    try send(&app, &tc, 'f');
    const discussions = &app.reader.?.discussions;
    try app.update(.{ .reply = .{ .kind = .forums, .generation = discussions.generation, .arena = .init(a), .data = .{ .forums = &.{.{ .id = 7, .title = "General", .num_threads = 4 }} } } }, &tc.ctx);
    try send(&app, &tc, chasen.Key.enter);
    const topic_generation = discussions.generation;
    try send(&app, &tc, 'b');
    try app.update(.{ .reply = .{ .kind = .topics, .generation = topic_generation, .arena = .init(a), .data = .{ .topics = .{} } } }, &tc.ctx);
    try std.testing.expectEqual(.forums, discussions.screen);
    try std.testing.expect(discussions.topics_reply == null);
    try send(&app, &tc, 'b');
    try std.testing.expect(!app.reader.?.in_forums);
    try send(&app, &tc, chasen.Key.escape);
    try std.testing.expectEqual(Screen.library, app.screen);
    try std.testing.expectEqual(@as(u32, 19), page.list.current().?.id);
    try std.testing.expectEqualStrings("game", page.input.text());
}
fn send(app: *App, tc: *chasen.testing.TestCtx(App.Msg), cp: u21) !void {
    try app.update(app.handleEvent(.{ .key_press = .{ .codepoint = cp } }).?, &tc.ctx);
}
