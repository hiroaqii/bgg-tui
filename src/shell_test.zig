const std = @import("std");
const chasen = @import("chasen");
const Store = @import("config.zig").Store;
const App = @import("app.zig").App;
const Screen = @FieldType(App, "screen");

test "setup pastes a whole token before an emoji and returns to the menu on Enter" {
    var store = Store.defaults(std.testing.allocator);
    defer store.deinit();
    var ctx: chasen.testing.TestCtx(App.Msg) = undefined;
    ctx.init(std.testing.allocator, std.testing.io);
    defer ctx.deinit();
    var app = App.create(&store);
    try app.init(&ctx.ctx);
    defer app.deinit(.{ .allocator = std.testing.allocator, .io = std.testing.io });
    try dispatch(&app, &ctx, .{ .paste = "🔧!" });
    try send(&app, &ctx, chasen.Key.home);
    var pasted = "e\u{301}👩\t\u{200d}\r\n🚀\x7f\u{85}?".*;
    try dispatch(&app, &ctx, .{ .paste = &pasted });
    @memset(&pasted, 0);
    try dispatch(&app, &ctx, .{ .paste = "bad\xff" });
    try send(&app, &ctx, chasen.Key.enter);
    try std.testing.expectEqualStrings("e\u{301}👩‍🚀?🔧!", store.token);
    try std.testing.expectEqualStrings("", app.home.?.token.text());
    try std.testing.expectEqual(Screen.menu, app.screen);
    try send(&app, &ctx, '?');
    try std.testing.expect(app.help);
    try dispatch(&app, &ctx, .{ .paste = "ignored by help" });
    try std.testing.expect(app.help);
    try send(&app, &ctx, chasen.Key.escape);
    try std.testing.expect(!app.help);
    try std.testing.expect(!ctx.shouldQuit());
    try send(&app, &ctx, chasen.Key.escape);
    try std.testing.expect(ctx.shouldQuit());
}

test "search inserts one composed key before existing combining text" {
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
    try dispatch(&app, &tc, .{ .paste = "\u{301}tail" });
    try send(&app, &tc, chasen.Key.home);
    var composed = "👩‍🚀e\u{308}".*;
    try dispatch(&app, &tc, .{ .key_press = .{
        .codepoint = chasen.Key.multicodepoint,
        .text = &composed,
    } });
    @memset(&composed, 0);
    try dispatch(&app, &tc, .{ .key_press = .{ .codepoint = 'x', .text = "x\xff" } });
    try dispatch(&app, &tc, .{ .key_press = .{ .codepoint = '?', .text = "?" } });
    try std.testing.expectEqualStrings(
        "👩‍🚀e\u{308}\u{301}?tail",
        app.library.?.search.input.text(),
    );
    try std.testing.expect(!app.help);
    try send(&app, &tc, chasen.Key.escape);
    try std.testing.expectEqual(Screen.menu, app.screen);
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
    }) |event| try dispatch(&app, &tc, event);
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
    try dispatch(&app, &tc, .{ .paste = "game" });
    try send(&app, &tc, chasen.Key.enter);
    const page = &app.library.?.search;
    try app.update(.{ .reply = .{ .generation = page.pending.generation, .kind = .search, .arena = .init(a), .data = .{ .search = &.{
        .{ .id = 24, .name = "Zulu" }, .{ .id = 17, .name = "Alpha Beta" }, .{ .id = 19, .name = "Alpha Echo" },
    } } } }, &tc.ctx);
    try send(&app, &tc, 's');
    try send(&app, &tc, '/');
    try dispatch(&app, &tc, .{ .paste = "pha" });
    try send(&app, &tc, chasen.Key.home);
    try dispatch(&app, &tc, .{ .key_press = .{
        .codepoint = chasen.Key.multicodepoint,
        .text = "al",
    } });
    try std.testing.expectEqualStrings("alpha", page.list.filter.text());
    try send(&app, &tc, chasen.Key.down);
    try dispatch(&app, &tc, .{ .paste = "bad\xff" });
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
    try dispatch(app, tc, .{ .key_press = .{ .codepoint = cp } });
}

fn dispatch(app: *App, tc: *chasen.testing.TestCtx(App.Msg), event: chasen.Event) !void {
    try app.update(app.handleEvent(event).?, &tc.ctx);
}
