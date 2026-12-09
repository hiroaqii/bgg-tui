//! The document caches the sorted, wrapped posts. Scrolling reads those rows
//! directly and never reparses a post or allocates a new copy of its body.
const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const types = @import("../../bgg/types.zig");
const config = @import("../../config.zig");
const display = @import("../../shell/display.zig");
const docs = @import("../../widgets/document.zig");
const markup = @import("../../widgets/markup.zig");
const date = @import("date.zig");

pub const Thread = struct {
    doc: docs.Document,
    offset: usize = 0,
    newest: bool = false,
    open_failed: bool = false,
    dimensions: chasen.Size = .{ .width = 80, .height = 24 },

    pub fn init(a: std.mem.Allocator) Thread {
        return .{ .doc = docs.Document.init(a) };
    }
    pub fn reset(self: *Thread) void {
        const dimensions = self.dimensions;
        const a = self.doc.arena.child_allocator;
        self.doc.deinit();
        self.* = init(a);
        self.dimensions = dimensions;
    }
    pub fn build(self: *Thread, data: types.Thread, store: *const config.Store, today: i64) !void {
        var replacement = docs.Document.init(self.doc.arena.child_allocator);
        errdefer replacement.deinit();
        const a = replacement.allocator();
        const articles = try a.dupe(types.Article, data.articles);
        std.mem.sort(types.Article, articles, self.newest, dateOrder);
        const width = @max(1, @min(self.dimensions.width -| 4, store.thread_width));
        const bar = try a.alloc(u8, @as(usize, width) * "─".len);
        for (0..width) |i| @memcpy(bar[i * "─".len ..][0.."─".len], "─");
        for (articles, 0..) |article, i| {
            if (i > 0) {
                try replacement.add(.{});
                try replacement.add(.{ .text = bar, .muted = true });
                try replacement.add(.{});
            }
            const header = try replacement.fmt("■ {s}", .{article.username});
            try replacement.add(.{ .label = header, .text = try date.render(a, article.post_date, store.date_format, today), .col = chasen.text.displayWidth(header) +| 2, .muted = true });
            const body = std.mem.trim(u8, try markup.plain(a, article.body), " \r\t\n");
            const start = replacement.lines.items.len;
            if (body.len > 0) try replacement.wrap(body, width);
            for (replacement.lines.items[start..]) |*line| {
                if (std.mem.startsWith(u8, line.text, ">")) line.muted = true;
            }
        }
        self.doc.deinit();
        self.doc = replacement;
        self.offset = @min(self.offset, self.maximum(store));
    }

    fn dateOrder(newest: bool, lhs: types.Article, rhs: types.Article) bool {
        const left = date.order(lhs.post_date, false);
        const right = date.order(rhs.post_date, false);
        return if (newest) left > right else left < right;
    }

    fn layout(store: *const config.Store, height: u16) struct { title: u16, top: u16, visible: u16, footer: u16 } {
        const margin: u16 = if (std.mem.eql(u8, store.density, "compact")) 8 else if (std.mem.eql(u8, store.density, "relaxed")) 16 else 12;
        const desired = @max(1, (height +| 1) -| margin);
        const title = (height -| (desired +| 6)) / 2;
        const top = @min(height -| 1, title + 3);
        const visible = @max(1, @min(desired, height -| top -| 3));
        return .{ .title = title, .top = top, .visible = visible, .footer = @min(height -| 1, top +| visible +| 2) };
    }
    fn maximum(self: *const Thread, store: *const config.Store) usize {
        return self.doc.lines.items.len -| layout(store, self.dimensions.height -| 5).visible;
    }
    pub fn scroll(self: *Thread, key: chasen.Key, store: *const config.Store) void {
        const last = self.maximum(store);
        const visible = layout(store, self.dimensions.height -| 5).visible;
        if (key.matches('j', .{}) or key.matches(chasen.Key.down, .{})) self.offset = @min(last, self.offset + 1) else if (key.matches('k', .{}) or key.matches(chasen.Key.up, .{})) self.offset -|= 1 else if (key.matches(chasen.Key.page_down, .{})) self.offset = @min(last, self.offset + visible) else if (key.matches(chasen.Key.page_up, .{})) self.offset -|= visible else if (key.matches(chasen.Key.home, .{})) self.offset = 0 else if (key.matches(chasen.Key.end, .{})) self.offset = last;
    }
    pub fn view(self: *const Thread, body: *chasen.Surface, p: display.Palette, store: *const config.Store, data: ?types.Thread, failure: ?anyerror, id: u32) !void {
        var area = display.center(body, store.thread_width, body.size().height);
        const l = layout(store, area.size().height);
        if (data) |t| {
            _ = area.borrowTextAt(.{ .col = 0, .row = l.title }, t.subject, p.title);
            _ = try area.printAt(
                .{ .col = 0, .row = l.title + 1 },
                p.subtle,
                "{d} posts · {s}",
                .{ t.articles.len, if (self.newest) @as([]const u8, "↓New") else "↑Old" },
            );
            try self.doc.draw(&area, l.top, l.visible, self.offset, p);
            if (self.open_failed) {
                _ = try area.printAt(
                    .{ .col = 0, .row = l.top + l.visible },
                    p.focus,
                    "Open https://boardgamegeek.com/thread/{d}",
                    .{id},
                );
            }
        } else {
            const message = ui.MessageBlock.init(.{
                .title = if (failure == null) "Thread" else "Could not load thread.",
                .message = if (failure) |err| @errorName(err) else "Loading thread...",
            });
            message.view(&area, .{});
        }
        try display.hints(&area, l.footer, &.{
            ui.key_hint.item("↑/↓/j/k", "scroll"),
            ui.key_hint.item("s", "sort"),
            ui.key_hint.item("o", "open BGG"),
            ui.key_hint.item("b", "back"),
            ui.key_hint.item("Esc/m", "menu"),
            ui.key_hint.item("q", "quit"),
        }, p, false, 1);
    }
};
