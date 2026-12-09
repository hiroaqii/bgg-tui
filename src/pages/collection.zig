const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const bgg = @import("../bgg/root.zig");
const config = @import("../config.zig");
const jobs = @import("../jobs.zig");
const catalog = @import("../widgets/catalog.zig");
const layout = @import("../widgets/catalog_view.zig");
const table = @import("../widgets/game_table.zig");
const display = @import("../shell/display.zig");

const status_names = [_][]const u8{ "Owned", "Prev owned", "For trade", "Want", "Want to play", "Want to buy", "Wishlist", "Preordered" };
const picker_rows: u16 = 1 + status_names.len + 1;

pub const State = struct {
    list: catalog.List,
    username: ui.TextInput,
    saved_default: []const u8 = "",
    pending: catalog.Pending = .{},
    status_picker: ?ui.FocusList = null,
    save_failed: bool = false,
    screen: enum { form, loading, games } = .form,
    error_text: ?[]const u8 = null,

    pub fn init(a: std.mem.Allocator) !State {
        var username = try ui.TextInput.init(a, .{ .placeholder = "BGG username" });
        errdefer username.deinit();
        return .{ .username = username, .list = try catalog.List.init(a, "Filter collection") };
    }

    pub fn deinit(self: *State) void {
        self.list.allocator.free(self.saved_default);
        self.username.deinit();
        self.list.deinit();
    }

    pub fn enter(self: *State, store: *const config.Store) !catalog.Action {
        if (!std.mem.eql(u8, self.saved_default, store.username)) {
            var input = try ui.TextInput.init(self.list.allocator, .{
                .placeholder = "BGG username",
                .value = store.username,
            });
            errdefer input.deinit();
            const remembered = try self.list.allocator.dupe(u8, store.username);
            self.list.allocator.free(self.saved_default);
            self.saved_default = remembered;
            self.username.deinit();
            self.username = input;
            self.showForm();
        }
        if (self.list.status_mask != store.status_mask) {
            self.list.status_mask = store.status_mask;
            self.list.rebuild();
        }
        return .none;
    }

    pub fn leave(_: *State) void {}

    fn showForm(self: *State) void {
        self.pending.kind = null;
        self.list.reset();
        self.status_picker = null;
        self.error_text = null;
        self.save_failed = false;
        self.screen = .form;
    }

    pub fn title(_: *const State) []const u8 {
        return "collection";
    }

    pub fn allowsHelp(self: *const State) bool {
        return self.screen == .games and !self.list.filtering;
    }

    fn submit(self: *State) catalog.Action {
        const user = std.mem.trim(u8, self.username.text(), " \t\r\n");
        if (user.len == 0) {
            self.error_text = "BGG username is required";
            return .none;
        }
        self.screen = .loading;
        self.error_text = null;
        self.status_picker = null;
        return self.pending.start(.{ .collection = user });
    }

    pub fn event(self: *State, e: chasen.Event, store: *config.Store, io: std.Io) !catalog.Action {
        switch (self.screen) {
            .form => {
                if (catalog.key(e, chasen.Key.escape)) return .menu;
                if (try self.username.applyEvent(e) == .submit) return self.submit();
            },
            .loading => {
                if (catalog.key(e, chasen.Key.escape)) return .menu;
            },
            .games => {
                if (self.status_picker != null) return self.pickerEvent(e, store, io);
                if (try self.list.event(e)) |action| return action;
                if (catalog.key(e, chasen.Key.escape) or catalog.key(e, 'm')) return .menu;
                if (catalog.key(e, 'q')) return .quit;
                if (catalog.key(e, 'u')) self.showForm();
                if (catalog.key(e, 'r')) return self.submit();
                if (catalog.key(e, 's')) self.status_picker = ui.FocusList.init(status_names.len + 1);
            },
        }
        return .none;
    }

    fn pickerEvent(self: *State, e: chasen.Event, store: *config.Store, io: std.Io) !catalog.Action {
        const picker = &self.status_picker.?;
        if (catalog.key(e, chasen.Key.up) or catalog.key(e, 'k')) picker.movePrev();
        if (catalog.key(e, chasen.Key.down) or catalog.key(e, 'j')) picker.moveNext();
        if (catalog.key(e, chasen.Key.escape)) {
            self.status_picker = null;
            self.save_failed = false;
        } else if (catalog.key(e, chasen.Key.enter)) {
            const index = picker.focused();
            const previous = store.status_mask;
            store.status_mask = if (index == status_names.len) 0 else previous ^ statusBit(index);
            store.save(io) catch {
                store.status_mask = previous;
                self.save_failed = true;
                return .none;
            };
            self.save_failed = false;
            self.list.status_mask = store.status_mask;
            self.list.rebuild();
        }
        return .none;
    }

    pub fn accept(self: *State, reply: jobs.Reply) !catalog.Action {
        if (!self.pending.finish(reply) or reply.kind != .collection) {
            catalog.release(reply);
            return .none;
        }
        if (reply.failure) |err| {
            self.showForm();
            self.error_text = @errorName(err);
            catalog.release(reply);
            return .none;
        }
        try self.list.install(reply, reply.data.?.collection);
        self.screen = .games;
        return .none;
    }

    pub fn coverCandidate(self: *const State) ?bgg.Game {
        return if (self.screen == .games) self.list.current() else null;
    }

    fn coverRect(self: *const State, size: chasen.Size, store: *const config.Store) ?chasen.Rect {
        return table.previewRect(size, store, if (self.list.filtering) 6 else 5, if (self.status_picker != null) picker_rows + 1 else 1);
    }

    pub fn coverVisible(self: *const State, size: chasen.Size, store: *const config.Store) bool {
        return self.coverCandidate() != null and self.coverRect(table.listSize(size, store), store) != null;
    }

    pub fn coverSurface(self: *const State, body: *chasen.Surface, store: *const config.Store) ?chasen.Surface {
        if (self.coverCandidate() == null) return null;
        var area = layout.listArea(body, store.list_width);
        return area.child(self.coverRect(area.size(), store) orelse return null);
    }

    pub fn view(self: *const State, body: *chasen.Surface, p: display.Palette, store: *const config.Store, frame: u64) !void {
        if (self.screen == .form) return layout.prompt(body, p, &self.username, "Collection", "User: ", if (self.error_text) |text|
            .{ .heading = "Could not load collection.", .description = text }
        else
            .{ .heading = "Load collection", .description = "Enter a BGG username and press Enter." }, "load");

        var area = layout.listArea(body, store.list_width);
        _ = area.borrowTextAt(.{ .col = 0, .row = 0 }, "Collection", p.title);
        if (self.screen == .loading) {
            layout.loading(&area, "Collection", "Loading BoardGameGeek collection...", p, frame);
            return layout.footer(&area, p, &.{layout.hint("Esc", "menu")}, 1);
        }

        if (self.save_failed) {
            _ = area.borrowTextAt(
                .{ .col = 0, .row = 1 },
                "Could not save status filter. Press Enter to retry.",
                p.muted,
            );
        }
        try self.drawStatus(&area, p);
        if (self.list.status_count == 0) {
            if (self.list.games.len == 0) {
                layout.message(&area, "No collection items", "BGG did not return any games for this collection.", false);
            } else layout.message(&area, "No status matches", "No collection items match the selected statuses.", false);
        } else {
            if (self.list.filtering) layout.textField(&area, &self.list.filter, 4, "Filter: ", p.subtle);
            if (self.list.current() == null) {
                layout.message(&area, "No matches", "No collection items match the filter.", true);
            } else {
                try layout.position(&area, &self.list, " games  ♥ User Rating  ★ Rating  #Rank", p);
                const top: u16 = if (self.list.filtering) 6 else 5;
                const reserved: u16 = if (self.status_picker != null) picker_rows + 3 else if (self.list.filtering) 2 else 3;
                const panel = self.coverRect(area.size(), store);
                var rows = layout.rows(&area, top, reserved, if (panel) |rect| rect.col - 2 else area.size().width);
                try table.draw(&rows, &self.list, .collection, p, .{ .name = store.selection, .frame = frame });
            }
        }
        if (self.status_picker) |focus| {
            self.drawPicker(&area, p, focus);
            try layout.footer(&area, p, &.{ layout.move, layout.hint("Enter", "toggle"), layout.hint("Esc", "close") }, 1);
        } else if (self.list.filtering) {
            try layout.footer(&area, p, &layout.filter_hints, 1);
        } else try layout.footer(&area, p, &.{
            layout.move,              layout.detail,                layout.filter,            layout.hint("s", "status"), layout.hint("r", "refresh"),
            layout.hint("u", "user"), layout.hint("Esc/m", "menu"), layout.hint("q", "quit"),
        }, 2);
    }

    fn drawStatus(self: *const State, area: *chasen.Surface, p: display.Palette) !void {
        if (self.list.status_mask == 0) {
            _ = area.borrowTextAt(.{ .col = 0, .row = 3 }, "Status: All", p.subtle);
            return;
        }
        var labels: [status_names.len][]const u8 = undefined;
        var count: usize = 0;
        for (status_names, 0..) |name, i| {
            if (self.list.status_mask & statusBit(i) == 0) continue;
            labels[count] = name;
            count += 1;
        }
        const text = try std.mem.join(area.frameAllocator(), ", ", labels[0..count]);
        _ = try area.printAt(.{ .col = 0, .row = 3 }, p.subtle, "Status: {s}", .{text});
    }

    fn drawPicker(self: *const State, area: *chasen.Surface, p: display.Palette, focus: ui.FocusList) void {
        const top = @max(5, area.size().height -| (picker_rows + 1));
        _ = area.borrowTextAt(
            .{ .col = 0, .row = top },
            "Status Filter",
            .{ .bold = true, .fg = .gray },
        );
        for (0..status_names.len + 1) |i| {
            const row = top + 1 + @as(u16, @intCast(i));
            if (row >= area.size().height) break;
            _ = area.borrowTextAt(
                .{ .col = 0, .row = row },
                if (focus.isFocused(i)) "> " else "  ",
                .{ .bold = focus.isFocused(i) },
            );
            if (i == status_names.len) {
                _ = area.borrowTextAt(.{ .col = 6, .row = row }, "Show All (clear)", p.muted);
                break;
            }
            const checked = self.list.status_mask & statusBit(i) != 0;
            _ = area.borrowTextAt(
                .{ .col = 2, .row = row },
                if (checked) "[x]" else "[ ]",
                .{ .fg = if (checked) p.accent else .gray },
            );
            _ = area.borrowTextAt(.{ .col = 6, .row = row }, status_names[i], .{});
        }
    }
};

fn statusBit(i: usize) u8 {
    return @as(u8, 1) << @intCast(i);
}

test "default username is editable and a status toggle remaps selected source before opening detail" {
    const a = std.testing.allocator;
    var store = config.Store.defaults(a);
    defer store.deinit();
    try store.setText(.username, "example");
    var state = try State.init(a);
    defer state.deinit();
    try std.testing.expect(try state.enter(&store) == .none);
    const enter_key: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.enter } };
    const home_key: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.home } };
    _ = try state.event(home_key, &store, std.testing.io);
    _ = try state.event(.{ .key_press = .{
        .codepoint = chasen.Key.multicodepoint,
        .text = "e\u{301}?",
    } }, &store, std.testing.io);
    const load = (try state.event(enter_key, &store, std.testing.io)).request;
    try std.testing.expectEqualStrings("e\u{301}?example", load.query.collection);
    try std.testing.expectEqualStrings("example", store.username);
    _ = try state.accept(.{ .generation = load.generation, .kind = .collection, .arena = .init(a), .data = .{
        .collection = &.{ .{ .id = 1, .status = 2 }, .{ .id = 19, .status = 1 } },
    } });
    _ = try state.event(.{ .key_press = .{ .codepoint = 's' } }, &store, std.testing.io);
    _ = try state.event(enter_key, &store, std.testing.io);
    try std.testing.expectEqual(@as(u8, 1), store.status_mask);
    _ = try state.event(.{ .key_press = .{ .codepoint = chasen.Key.escape } }, &store, std.testing.io);
    try std.testing.expectEqual(@as(u32, 19), (try state.event(enter_key, &store, std.testing.io)).detail);
    state.leave();
    _ = try state.enter(&store);
    try std.testing.expectEqual(@as(u32, 19), state.coverCandidate().?.id);
}

test "failed status save rolls back both models and keeps the picker available for retry" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &dir);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "file", .data = "fixture" });
    var store = config.Store.defaults(a);
    defer store.deinit();
    store.path = try std.fs.path.join(a, &.{ dir[0..n], "file", "config.toml" });
    var state = try State.init(a);
    defer state.deinit();
    state.screen = .games;
    _ = try state.event(.{ .key_press = .{ .codepoint = 's' } }, &store, std.testing.io);
    const enter_key: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.enter } };
    _ = try state.event(enter_key, &store, std.testing.io);
    try std.testing.expect(state.save_failed and state.status_picker != null);
    try std.testing.expectEqual(@as(u8, 0), store.status_mask);
    try std.testing.expectEqual(@as(u8, 0), state.list.status_mask);
    a.free(store.path.?);
    store.path = null;
    _ = try state.event(enter_key, &store, std.testing.io);
    try std.testing.expect(!state.save_failed);
    try std.testing.expectEqual(@as(u8, 1), state.list.status_mask);
}
