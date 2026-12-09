const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const bgg = @import("../bgg/types.zig");
const jobs = @import("../jobs.zig");
const Store = @import("../config.zig").Store;
const display = @import("../shell/display.zig");
const Document = @import("../widgets/document.zig").Document;
const summary = @import("detail/summary.zig");

pub const Action = enum { none, back, menu, quit, forums, open_browser };
pub const State = struct {
    generation: u64 = 0,
    id: u32 = 0,
    reply: ?jobs.Reply = null,
    document: Document,
    scroll: usize = 0,
    open_failed: bool = false,
    browser_generation: u64 = 0,
    dimensions: chasen.Size = .{ .width = 80, .height = 24 },

    pub fn init(a: std.mem.Allocator) State {
        return .{ .document = Document.init(a) };
    }
    pub fn deinit(self: *State) void {
        self.document.deinit();
        if (self.reply) |*r| r.deinit();
    }
    pub fn open(self: *State, id: u32) void {
        self.generation += 1;
        self.id = id;
        self.browser_generation += 1;
        self.open_failed = false;
        self.scroll = 0;
        if (self.reply) |*r| r.deinit();
        self.reply = null;
        self.document.lines.clearRetainingCapacity();
    }
    pub fn accept(self: *State, reply: jobs.Reply, store: *const Store) !void {
        var owned = reply;
        if (reply.generation != self.generation) {
            owned.deinit();
            return;
        }
        if (self.reply) |*old| old.deinit();
        self.reply = owned;
        try self.reflow(store);
    }
    pub fn game(self: *const State) ?bgg.Game {
        const response = self.reply orelse return null;
        const data = response.data orelse return null;
        return data.detail.game;
    }
    pub fn reflow(self: *State, store: *const Store) !void {
        const response = self.reply orelse return;
        const data = response.data orelse return;
        var doc = Document.init(self.document.arena.child_allocator);
        errdefer doc.deinit();
        try summary.build(&doc, data.detail, self.textWidth(store));
        self.document.deinit();
        self.document = doc;
        self.scroll = @min(self.scroll, self.maxScroll(store));
    }
    fn width(self: *const State, store: *const Store) u16 {
        return @min(store.detail_width, self.dimensions.width -| 4);
    }
    fn panelWidth(self: *const State, store: *const Store) u16 {
        if (self.game() == null) return 0;
        if (!store.show_images or std.mem.eql(u8, store.image_protocol, "off") or self.width(store) < 86 or self.visible(store) < 6) return 0;
        return @min(28, self.width(store) / 3);
    }
    fn textWidth(self: *const State, store: *const Store) u16 {
        const panel = self.panelWidth(store);
        return self.width(store) -| (if (panel > 0) panel + 2 else 0);
    }
    fn overhead(store: *const Store) u16 {
        if (std.mem.eql(u8, store.density, "compact")) return 8;
        if (std.mem.eql(u8, store.density, "relaxed")) return 16;
        return 12;
    }
    fn visible(self: *const State, store: *const Store) u16 {
        return @max(1, self.dimensions.height -| 2 -| overhead(store));
    }
    fn maxScroll(self: *const State, store: *const Store) usize {
        return self.document.lines.items.len -| self.visible(store);
    }
    pub fn event(self: *State, e: chasen.Event, store: *const Store) Action {
        if (e != .key_press) return .none;
        switch (e.key_press.codepoint) {
            'q' => return .quit,
            'm' => return .menu,
            'b', chasen.Key.escape => return .back,
            'o' => return .open_browser,
            'f' => if (self.game() != null) return .forums,
            'j', chasen.Key.down => self.scroll = @min(self.scroll + 1, self.maxScroll(store)),
            'k', chasen.Key.up => self.scroll -|= 1,
            chasen.Key.page_down => self.scroll = @min(self.scroll + self.visible(store), self.maxScroll(store)),
            chasen.Key.page_up => self.scroll -|= self.visible(store),
            chasen.Key.home => self.scroll = 0,
            chasen.Key.end => self.scroll = self.maxScroll(store),
            else => {},
        }
        return .none;
    }
    pub fn coverVisible(self: *const State, store: *const Store) bool {
        return self.panelWidth(store) != 0;
    }
    pub fn coverSurface(self: *const State, body: *chasen.Surface, store: *const Store) ?chasen.Surface {
        const w = self.panelWidth(store);
        if (w == 0) return null;
        var area = display.center(body, self.width(store), body.size().height);
        return area.child(.{ .col = area.size().width -| w, .row = (overhead(store) - 2) / 3, .width = w, .height = @min(14, self.visible(store)) });
    }
    pub fn view(self: *const State, body: *chasen.Surface, p: display.Palette, store: *const Store) !void {
        var area = display.center(body, self.width(store), body.size().height);
        const top = (overhead(store) - 2) / 3;
        const height = self.visible(store);
        if (self.game() != null) {
            try self.document.draw(&area, top, height, self.scroll, p);
        } else if (self.reply) |r| {
            _ = try area.printAt(
                .{ .col = 0, .row = top },
                p.focus,
                "Failed to load game: {s}",
                .{@errorName(r.failure orelse error.NoGame)},
            );
        } else _ = area.borrowTextAt(.{ .col = 0, .row = top }, "Loading game detail...", p.subtle);
        if (self.open_failed) {
            _ = try area.printAt(
                .{ .col = 0, .row = top +| height +| 1 },
                p.focus,
                "Open https://boardgamegeek.com/boardgame/{d}",
                .{self.id},
            );
        }
        try display.hints(&area, top +| height +| 2, &.{
            ui.key_hint.item("↑/↓/j/k", "scroll"),
            ui.key_hint.item("o", "open BGG"),
            ui.key_hint.item("f", "forums"),
            ui.key_hint.item("b/Esc", "back"),
            ui.key_hint.item("m", "menu"),
            ui.key_hint.item("q", "quit"),
        }, p, false, 1);
    }
};

test "late game detail cannot replace a newly opened game" {
    var state = State.init(std.testing.allocator);
    defer state.deinit();
    const store = Store.defaults(std.testing.allocator);
    state.open(12);
    const old = state.generation;
    state.open(13);
    try state.accept(jobs.Reply.failed(std.testing.allocator, .detail, old, error.NotFound), &store);
    try std.testing.expect(state.reply == null);
    try std.testing.expectEqual(@as(u32, 13), state.id);
}

test "detail uses the full text width when the preview cannot be displayed" {
    const a = std.testing.allocator;
    var page = State.init(a);
    defer page.deinit();
    page.reply = .{ .generation = 1, .kind = .detail, .arena = .init(a), .data = .{ .detail = .{ .game = .{ .id = 13, .image = "https://example.test/a.png" } } } };
    var store = Store.defaults(a);
    defer store.deinit();
    page.dimensions = .{ .width = 120, .height = 36 };
    try std.testing.expectEqual(@as(u16, 60), page.textWidth(&store));
    try store.setText(.image_protocol, "off");
    try std.testing.expectEqual(@as(u16, 90), page.textWidth(&store));
    try store.setText(.image_protocol, "auto");
    page.dimensions.width = 89;
    try std.testing.expectEqual(@as(u16, 85), page.textWidth(&store));
}

test "a game without cover art or description keeps its reader layout" {
    const a = std.testing.allocator;
    var page = State.init(a);
    defer page.deinit();
    var store = Store.defaults(a);
    defer store.deinit();
    page.dimensions = .{ .width = 120, .height = 36 };
    page.open(19);
    try page.accept(.{ .kind = .detail, .generation = page.generation, .arena = .init(a), .data = .{ .detail = .{ .game = .{ .id = 19, .name = "Sparse" } } } }, &store);
    try std.testing.expect(page.coverVisible(&store));
    try std.testing.expectEqualStrings("No description available.", page.document.lines.getLast().text);
}
