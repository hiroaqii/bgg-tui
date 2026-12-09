const std = @import("std");
const chasen = @import("chasen");
const bgg = @import("../../bgg/types.zig");
const xml = @import("../../bgg/document.zig");
const decode = @import("../../bgg/forums.zig");
const config = @import("../../config.zig");
const display = @import("../../shell/display.zig");
const jobs = @import("../../jobs.zig");
const pages = @import("../forums.zig");

fn reply(request: pages.Action) !jobs.Reply {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const data: bgg.Data = switch (request.request.query) {
        .forums => .{ .forums = try decode.list(a, try xml.parse(a, @embedFile("../../bgg/fixtures/forumlist_response.xml"))) },
        .topics => |q| .{ .topics = try decode.topics(a, try xml.parse(a, @embedFile("../../bgg/fixtures/forum_response.xml")), q.page) },
        .thread => .{ .thread = try decode.thread(a, try xml.parse(a, @embedFile("../../bgg/fixtures/thread_response.xml"))) },
        else => unreachable,
    };
    return .{ .generation = request.request.generation, .kind = request.request.query, .data = data, .arena = arena };
}

test "open sorted forum, read thread, scroll, resize, change post ordering and retain topic focus" {
    const a = std.testing.allocator;
    const store = config.Store.defaults(a);
    var state = pages.State.init(a);
    defer state.deinit();
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(120, 36);
    defer terminal.deinit();
    const p = display.Palette.init("default");
    var body = display.frame(&terminal.surface, p, "rounded", "BoardGameGeek");
    try state.resize(terminal.surface.size(), &store);
    const first = try state.open(.{ .id = 13, .name = "CATAN" }, std.testing.io);
    _ = try state.accept(try reply(first), &store);
    try state.view(&body, p, &store, 0);
    try terminal.expectCellText(.{ .col = 42, .row = 17 }, ">");
    const enter: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.enter } };
    const second = try state.event(enter, &store);
    try std.testing.expectEqual(@as(u32, 21), second.request.query.topics.id);
    _ = try state.accept(try reply(second), &store);
    try state.view(&body, p, &store, 0);
    try terminal.expectCellText(.{ .col = 16, .row = 6 }, ">");
    const third = try state.event(enter, &store);
    try std.testing.expectEqual(@as(u32, 1001), third.request.query.thread);
    _ = try state.accept(try reply(third), &store);
    try state.view(&body, p, &store, 0);
    try terminal.expectCellText(.{ .col = 15, .row = 7 }, "■");
    try state.resize(.{ .width = 48, .height = 16 }, &store);
    _ = try state.event(.{ .key_press = .{ .codepoint = 'j' } }, &store);
    try std.testing.expect(state.thread.offset > 0);
    _ = try state.event(.{ .key_press = .{ .codepoint = 's' } }, &store);
    try std.testing.expectEqual(@as(usize, 0), state.thread.offset);
    try std.testing.expectEqualStrings("2024-12-26", state.thread.doc.lines.items[0].text);
    const launch = (try state.event(.{ .key_press = .{ .codepoint = 'o' } }, &store)).open_browser;
    _ = try state.event(.{ .key_press = .{ .codepoint = 'b' } }, &store);
    state.browserFailed(launch.id, launch.generation);
    try std.testing.expect(!state.thread.open_failed);
    try std.testing.expectEqual(pages.Screen.topics, state.screen);
    try std.testing.expectEqual(@as(usize, 0), state.topic_focus.focused());
    try std.testing.expectEqual(pages.Action.menu, try state.event(.{ .key_press = .{ .codepoint = chasen.Key.escape } }, &store));
}
