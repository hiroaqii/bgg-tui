const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const config = @import("../config.zig");
const jobs = @import("../jobs.zig");
const catalog = @import("../widgets/catalog.zig");
const layout = @import("../widgets/catalog_view.zig");
const display = @import("../shell/display.zig");

pub const State = struct {
    input: ui.TextInput,
    list: catalog.List,
    pending: catalog.Pending = .{},
    screen: enum { input, results } = .input,
    error_text: ?[]const u8 = null,

    pub fn init(a: std.mem.Allocator) !State {
        var input = try ui.TextInput.init(a, .{ .placeholder = "Search board games" });
        errdefer input.deinit();
        return .{ .input = input, .list = try catalog.List.init(a, "Filter search results") };
    }

    pub fn deinit(self: *State) void {
        self.input.deinit();
        self.list.deinit();
    }

    pub fn enter(self: *State, _: *const config.Store) !catalog.Action {
        self.pending.kind = null;
        self.screen = .input;
        self.error_text = null;
        self.list.reset();
        try self.input.update(.clear);
        return .none;
    }

    /// A reply may complete in the background. A fresh visit starts a new
    /// session, invalidating the previous request in enter().
    pub fn leave(_: *State) void {}

    pub fn title(self: *const State) []const u8 {
        return if (self.screen == .input) "search" else "search results";
    }

    pub fn allowsHelp(self: *const State) bool {
        return self.screen == .results and !self.list.filtering;
    }

    pub fn event(self: *State, e: chasen.Event) !catalog.Action {
        if (self.screen == .input) {
            if (catalog.key(e, chasen.Key.escape)) return .menu;
            if (try self.input.applyEvent(e) != .submit) return .none;
            const query = std.mem.trim(u8, self.input.text(), " \t\r\n");
            if (query.len < 3) {
                self.pending.kind = null;
                self.error_text = "Search query must be at least 3 characters";
                return .none;
            }
            self.error_text = null;
            self.screen = .results;
            return self.pending.start(.{ .search = query });
        }
        if (catalog.key(e, 'b')) {
            // A composed key in the filter can report 'b' as its base codepoint.
            const text = e.key_press.text orelse "";
            if (!self.list.filtering or text.len == 0 or std.ascii.eqlIgnoreCase(text, "b")) {
                self.screen = .input;
                return .none;
            }
        }
        if (self.pending.kind == null and self.error_text == null) {
            if (try self.list.event(e)) |action| return action;
        }
        if (catalog.key(e, 's')) self.list.toggleSort();
        if (catalog.key(e, chasen.Key.escape)) self.screen = .input;
        if (catalog.key(e, 'm')) return .menu;
        if (catalog.key(e, 'q')) return .quit;
        return .none;
    }

    /// Consumes even stale replies following Escape, re-entry or a newer query.
    pub fn accept(self: *State, reply: jobs.Reply) !catalog.Action {
        if (!self.pending.finish(reply) or reply.kind != .search) {
            catalog.release(reply);
            return .none;
        }
        if (reply.failure) |err| {
            self.error_text = @errorName(err);
            catalog.release(reply);
            return .none;
        }
        try self.list.install(reply, reply.data.?.search);
        return .none;
    }

    pub fn view(self: *const State, body: *chasen.Surface, p: display.Palette, store: *const config.Store, frame: u64) !void {
        if (self.screen == .input) {
            const guidance: layout.Guidance = if (self.error_text) |text|
                .{ .heading = "Could not search games.", .description = text }
            else if (self.pending.kind != null)
                .{ .heading = "Search board games", .description = "Search request is running..." }
            else if (self.list.owner != null)
                .{ .heading = "Search complete", .description = "Press Enter to run a new search." }
            else
                .{ .heading = "Search board games", .description = "Enter at least 3 characters and press Enter." };
            return layout.prompt(body, p, &self.input, "Search Games", "", guidance, "search");
        }
        var area = layout.listArea(body, store.list_width);
        const sort_label = if (self.list.alphabetical) "name" else "relevance";
        _ = try area.printAt(
            .{ .col = 0, .row = 0 },
            p.title,
            "Search Results ({s})",
            .{sort_label},
        );
        if (self.list.filtering and self.list.games.len != 0) layout.textField(&area, &self.list.filter, 4, "Filter: ", p.subtle);
        if (self.pending.kind != null) {
            layout.loading(&area, "Search Results", "Searching BoardGameGeek...", p, frame);
        } else if (self.error_text) |text| {
            layout.message(&area, "Could not search games.", text, false);
        } else if (self.list.games.len == 0) {
            layout.message(&area, "No results", "No games matched the current query.", false);
        } else if (self.list.current() == null) {
            layout.message(&area, "No matches", "No search results match the filter.", true);
        } else {
            try layout.position(&area, &self.list, "", p);
            _ = area.borrowTextAt(.{ .col = 10, .row = 2 }, sort_label, p.subtle);
            var list_area = layout.rows(&area, if (self.list.filtering) 6 else 4, 2, area.size().width);
            try layout.names(&list_area, &self.list, p, .{ .name = store.selection, .frame = frame });
        }
        const filtered = layout.filter_hints ++ [_]ui.key_hint.Item{layout.hint("b", "search")};
        try layout.footer(&area, p, if (self.list.filtering) &filtered else &.{
            layout.move, layout.detail, layout.filter, layout.sort, layout.hint("b/Esc", "search"), layout.menu, layout.hint("q", "quit"),
        }, 1);
    }
};

test "invalid search, superseded response and returning to the query" {
    var state = try State.init(std.testing.allocator);
    defer state.deinit();
    const enter_key: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.enter } };
    _ = try state.event(.{ .paste = "q?" });
    try std.testing.expect(try state.event(enter_key) == .none);
    try std.testing.expect(state.error_text != null);
    _ = try state.event(.{ .paste = "x" });
    const first = (try state.event(enter_key)).request;
    try std.testing.expect(state.screen == .results);
    _ = try state.event(.{ .key_press = .{ .codepoint = 'b' } });
    _ = try state.event(.{ .paste = "y" });
    const second = (try state.event(enter_key)).request;
    for ([_]u64{ first.generation, second.generation }) |generation| {
        _ = try state.accept(.{
            .generation = generation,
            .kind = .search,
            .data = .{ .search = &.{} },
            .failure = null,
            .arena = .init(std.testing.allocator),
        });
        try std.testing.expectEqual(generation == second.generation, state.list.owner != null);
    }
    _ = try state.event(.{ .key_press = .{ .codepoint = '/' } });
    _ = try state.event(.{ .paste = "a" });
    try std.testing.expect(!state.allowsHelp());
    _ = try state.event(.{ .key_press = .{ .codepoint = 'b', .text = "b\u{301}" } });
    try std.testing.expectEqualStrings("ab\u{301}", state.list.filter.text());
    _ = try state.event(.{ .key_press = .{ .codepoint = 'b', .text = "b" } });
    try std.testing.expectEqual(.input, state.screen);
    try std.testing.expectEqualStrings("q?xy", state.input.text());
    var store = config.Store.defaults(std.testing.allocator);
    _ = try state.enter(&store);
    try std.testing.expectEqualStrings("", state.input.text());
    _ = try state.event(.{ .paste = "猫" });
    const third = (try state.event(enter_key)).request;
    _ = try state.event(.{ .key_press = .{ .codepoint = 'b' } });
    _ = try state.event(.{ .key_press = .{ .codepoint = chasen.Key.backspace } });
    try std.testing.expect(try state.event(enter_key) == .none);
    _ = try state.accept(jobs.Reply.failed(std.testing.allocator, .search, third.generation, error.Timeout));
    try std.testing.expectEqualStrings("Search query must be at least 3 characters", state.error_text.?);
    try std.testing.expect(state.screen == .input);
}
