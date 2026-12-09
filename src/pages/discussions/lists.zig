const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const display = @import("../../shell/display.zig");
const bgg = @import("../../bgg/types.zig");
const motion = @import("../../shell/motion.zig");
const date = @import("date.zig");

const forum_hints = [_]ui.key_hint.Item{
    ui.key_hint.item("↑/↓/j/k", "move"),
    ui.key_hint.item("Enter", "threads"),
    ui.key_hint.item("b", "detail"),
    ui.key_hint.item("Esc/m", "menu"),
    ui.key_hint.item("q", "quit"),
};
const topic_hints = [_]ui.key_hint.Item{
    ui.key_hint.item("↑/↓/j/k", "move"),
    ui.key_hint.item("Enter", "read"),
    ui.key_hint.item("n/p", "page"),
    ui.key_hint.item("b", "forums"),
    ui.key_hint.item("Esc/m", "menu"),
    ui.key_hint.item("q", "quit"),
};

pub const Labels = struct {
    items: []const []const u8 = &.{},
    width: u16 = 0,

    /// Allocate labels once in the same response arena as their forum titles.
    pub fn init(a: std.mem.Allocator, items: []const bgg.Forum, style: []const u8, today: i64) !Labels {
        var title_width: u16 = 0;
        var digits: u16 = 0;
        for (items) |forum| {
            title_width = @max(title_width, chasen.text.displayWidth(forum.title));
            digits = @max(digits, @as(u16, @intCast(std.fmt.count("{d}", .{forum.num_threads}))));
        }
        // Measure the actual labels so the two-column list stays centered.
        const labels = try a.alloc([]const u8, items.len);
        var width: u16 = 0;
        for (items, labels) |forum, *label| {
            const formatted = try date.render(a, forum.last_post_date, style, today);
            const padding = title_width -| chasen.text.displayWidth(forum.title) +| 2;
            label.* = try std.fmt.allocPrint(a, "{[title]s}{[gap]s:>[pad]}{[count]d:>[digits]} threads{[separator]s}{[date]s}", .{
                .title = forum.title,
                .gap = "",
                .count = forum.num_threads,
                .separator = if (formatted.len > 0) @as([]const u8, " · ") else "",
                .date = formatted,
                .pad = padding,
                .digits = digits,
            });
            width = @max(width, chasen.text.displayWidth(label.*) +| 2);
        }
        return .{ .items = labels, .width = width };
    }
};

pub fn forums(body: *chasen.Surface, palette: display.Palette, game: []const u8, labels: Labels, focus: usize, loaded: bool, failure: ?anyerror, selection: []const u8, frame: u64) !void {
    var area = display.center(body, 88, 34);
    const a = area.frameAllocator();
    const title = try std.fmt.allocPrint(a, "{s} - Forums", .{game});
    if (labels.items.len == 0) {
        guidance(&area, if (loaded) "No forums" else title, if (loaded) "BGG did not return forums for this game." else "Loading BoardGameGeek forums...", failure);
        return display.hints(&area, area.size().height -| 1, &forum_hints, palette, false, 1);
    }
    const desired_height: u16 = @intCast(@min(34, labels.items.len + 6));
    var block = display.center(&area, 88, desired_height);
    const n = block.size().height -| 6;
    const visible = ui.ListViewport.visibleRange(labels.items.len, focus, n);
    const x = (block.size().width -| labels.width) / 2;
    ui.message_block.drawCenteredText(&block, 0, title, palette.title);
    const position = try std.fmt.allocPrint(a, "{d}/{d}", .{ focus + 1, labels.items.len });
    ui.message_block.drawCenteredText(&block, 2, position, palette.subtle);
    for (labels.items[visible.start..visible.end], visible.start..) |label, i| {
        const y: u16 = @intCast(4 + i - visible.start);
        if (i == focus) {
            _ = block.borrowTextAt(.{ .col = x, .row = y }, ">", .{});
            motion.focus(&block, x + 2, y, label, palette.focus, selection, frame);
        } else _ = block.borrowTextAt(.{ .col = x + 2, .row = y }, label, .{});
    }
    try display.hints(&block, block.size().height -| 1, &forum_hints, palette, true, 1);
}

pub fn topics(body: *chasen.Surface, p: display.Palette, title: []const u8, list: ?bgg.Topics, focus: usize, failure: ?anyerror, style: []const u8, today: i64, selection: []const u8, frame: u64) !void {
    var area = display.center(body, 88, 34);
    if (list) |page| {
        _ = area.borrowTextAt(.{ .col = 0, .row = 0 }, title, p.title);
        _ = try area.printAt(
            .{ .col = 0, .row = 2 },
            p.subtle,
            "Page {d} / {d}",
            .{ page.page, page.total_pages },
        );
        if (page.items.len == 0) guidance(&area, "No threads", "BGG did not return threads for this forum page.", null);
        const available = area.size().height -| 5;
        const range = ui.ListViewport.visibleRange(page.items.len, focus, @max(1, available / 2));
        for (page.items[range.start..range.end], range.start..) |topic, i| {
            const y: u16 = @intCast(4 + (i - range.start) * 2);
            if (y >= area.size().height -| 1) break;
            if (i == focus) {
                _ = area.borrowTextAt(.{ .col = 0, .row = y }, ">", .{});
                motion.focus(&area, 2, y, topic.subject, p.focus, selection, frame);
            } else _ = area.borrowTextAt(.{ .col = 2, .row = y }, topic.subject, .{});
            if (y + 1 < area.size().height -| 1) {
                _ = try area.printAt(.{ .col = 4, .row = y + 1 }, p.subtle, "{s} · {s} · {d} replies", .{
                    try date.render(area.frameAllocator(), topic.last_post_date, style, today), topic.author, topic.num_articles -| 1,
                });
            }
        }
    } else guidance(&area, title, "Loading BoardGameGeek threads...", failure);
    try display.hints(&area, area.size().height -| 1, &topic_hints, p, false, 1);
}

fn guidance(area: *chasen.Surface, title: []const u8, message: []const u8, failure: ?anyerror) void {
    const block = ui.MessageBlock.init(.{ .title = if (failure != null) "Could not load forums." else title, .message = if (failure) |err| @errorName(err) else message });
    block.view(area, .{});
}
