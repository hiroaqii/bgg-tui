const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");
const motion = @import("../shell/motion.zig");
const display = @import("../shell/display.zig");

const menu_items = [_]ui.Menu.Item{
    .{ .label = "Hot Games", .shortcut = "h" },
    .{ .label = "Search Games", .shortcut = "/" },
    .{ .label = "Collection", .shortcut = "c" },
    .{ .label = "Settings", .shortcut = "s" },
};

pub const Action = union(enum) {
    none,
    open_hot,
    open_search,
    open_collection,
    open_settings,
    quit,
    /// Borrowed until the next token edit. The config store copies this on success.
    submit_token: []const u8,
};

const destinations = [_]Action{ .open_hot, .open_search, .open_collection, .open_settings };
comptime {
    std.debug.assert(destinations.len == menu_items.len);
}

pub const State = struct {
    menu: ui.Menu = ui.Menu.init(.{ .items = &menu_items }),
    token: ui.PasswordInput,
    save_error: ?anyerror = null,

    pub fn init(allocator: std.mem.Allocator) !State {
        return .{ .token = try ui.PasswordInput.init(allocator, .{ .placeholder = "Paste BGG API token" }) };
    }

    pub fn deinit(self: *State) void {
        self.token.deinit();
    }

    pub fn clearToken(self: *State) void {
        self.token.update(.clear) catch unreachable;
    }

    pub fn menuEvent(self: *State, event: chasen.Event) Action {
        if (event != .key_press) return .none;
        const key = event.key_press;
        if (key.matches(chasen.Key.escape, .{}) or key.matches('q', .{})) return .quit;
        for (menu_items, destinations) |item, dest| {
            if (key.matches(item.shortcut.?[0], .{})) return dest;
        }
        const msg: ui.Menu.Msg = if (key.matches('j', .{}))
            .move_next
        else if (key.matches('k', .{}))
            .move_prev
        else
            self.menu.handleEvent(event) orelse return .none;
        if (msg == .activate) return destinations[msg.activate];
        self.menu.update(msg);
        return .none;
    }

    pub fn setupEvent(self: *State, event: chasen.Event) !Action {
        if (event == .paste) {
            // The Chasen event buffer expires after this dispatch.
            const utf8 = std.unicode.Utf8View.init(event.paste) catch return .none;
            var scalars = utf8.iterator();
            while (scalars.nextCodepoint()) |cp| {
                if (cp < ' ' or (cp >= 0x7f and cp <= 0x9f)) continue;
                try self.token.update(.{ .insert = cp });
            }
            return .none;
        }
        if (event == .key_press and event.key_press.matches(chasen.Key.escape, .{})) return .quit;
        const msg = self.token.handleEvent(event) orelse return .none;
        if (msg == .submit) {
            const text = std.mem.trim(u8, self.token.text(), " \t\r\n");
            return if (text.len == 0) .none else .{ .submit_token = text };
        }
        try self.token.update(msg);
        return .none;
    }

    pub fn viewMenu(self: *const State, body: *chasen.Surface, p: display.Palette, configured: bool) !void {
        return self.viewMenuAnimated(body, p, configured, "none", 0);
    }

    pub fn viewMenuAnimated(self: *const State, body: *chasen.Surface, p: display.Palette, configured: bool, selection: []const u8, frame: u64) !void {
        var area = display.center(body, 48, 12);
        ui.message_block.drawCenteredText(&area, 0, "Main menu", p.title);
        ui.message_block.drawCenteredText(&area, 2, if (configured) "BGG API token: configured" else "BGG API token: missing", p.muted);
        const rows = @as(u16, menu_items.len);
        var choices = area.child(.{
            .col = (area.size().width -| 25) / 2,
            .row = 4,
            .width = @min(25, area.size().width),
            .height = rows,
        });
        self.menu.view(&choices, .{ .shortcut_col = 24, .focused_style = p.focus, .show_cursor = false });
        if (self.menu.focusedItem()) |item| {
            motion.focus(&choices, 2, @intCast(self.menu.focusedIndex()), item.label, p.focus, selection, frame);
        }
        try display.hints(&area, 10, &.{
            ui.key_hint.item("↑/↓/j/k", "move"),
            ui.key_hint.item("Enter", "open"),
            ui.key_hint.item("Esc/q", "quit"),
        }, p, true, 1);
    }

    pub fn viewSetup(self: *const State, body: *chasen.Surface, p: display.Palette, can_save: bool) !void {
        var area = display.center(body, 56, 9);
        _ = area.borrowTextAt(0, 0, "Setup BGG API token", p.title);
        _ = area.borrowTextAt(0, 2, "BGG API access requires a token.", p.muted);
        _ = area.borrowTextAt(0, 3, "Enter a token to continue to the main menu.", p.muted);
        var field = area.child(.{ .col = 0, .row = 5, .width = @min(48, area.size().width), .height = 1 });
        self.token.view(&field, .{});
        if (self.save_error) |err| _ = try area.printAt(0, 6, p.focus, "Could not save token ({s})", .{@errorName(err)});
        const enter_hint = if (can_save) "save token and continue" else "use token for this session";
        try display.hints(&area, 7, &.{ ui.key_hint.item("Enter", enter_hint), ui.key_hint.item("Esc", "quit") }, p, false, 1);
    }
};

const help_sections = .{
    .{ "Global", &[_]ui.key_hint.Item{
        ui.key_hint.item("↑/↓/j/k", "move / scroll"),
        ui.key_hint.item("Enter", "open / select / save"),
        ui.key_hint.item("Esc/b", "back / cancel"),
        ui.key_hint.item("m", "main menu"),
        ui.key_hint.item("q", "quit"),
        ui.key_hint.item("?", "toggle help"),
    } },
    .{ "Screens and actions", &[_]ui.key_hint.Item{
        ui.key_hint.item("h", "hot games"),
        ui.key_hint.item("/", "search or filter"),
        ui.key_hint.item("c", "collection"),
        ui.key_hint.item("s", "settings / sort / status"),
        ui.key_hint.item("o", "open BGG page"),
        ui.key_hint.item("f", "forums from game detail"),
        ui.key_hint.item("n/p", "next / previous page"),
    } },
};

pub fn help(surface: *chasen.Surface, p: display.Palette, border: []const u8, version: []const u8) !void {
    surface.hideCursor();
    const overlay = ui.Overlay.frame(surface, .{
        .size = .{ .width = 68, .height = 26 },
        .panel = .{ .title = "Help", .border = display.borderFor(border), .border_style = p.border, .title_style = p.title },
    }) orelse return;
    overlay.view();
    var area = overlay.contentSurface();
    if (area.size().height == 0) return;
    const summary = try std.fmt.allocPrint(surface.frameAllocator(), "bgg-tui {s}", .{version});
    ui.message_block.drawCenteredText(&area, 0, summary, p.title);
    ui.message_block.drawCenteredText(&area, 1, "A terminal user interface for BoardGameGeek.", p.muted);
    ui.message_block.drawCenteredText(&area, 2, "https://github.com/hiroaqii/bgg-tui", p.subtle);
    const footer_row = area.size().height - 1;
    var row: u16 = 4;
    inline for (help_sections) |section| {
        if (row < footer_row) _ = area.borrowTextAt(0, row, section[0], p.title);
        row += 1;
        for (section[1]) |item| {
            if (row >= footer_row) break;
            _ = area.borrowTextAt(0, row, item.keys, p.focus);
            _ = area.borrowTextAt(18, row, item.action, p.muted);
            row += 1;
        }
        row += 1;
    }
    if (row < footer_row) _ = area.borrowTextAt(0, row, "Filter and text inputs keep printable keys as text.", p.subtle);
    ui.message_block.drawCenteredText(&area, footer_row, "Press any key to close", p.subtle);
}

test "menu selection and shortcuts open destinations" {
    var state = try State.init(std.testing.allocator);
    defer state.deinit();
    try std.testing.expect(state.menuEvent(.{ .key_press = .{ .codepoint = 'j' } }) == .none);
    try std.testing.expect(state.menuEvent(.{ .key_press = .{ .codepoint = chasen.Key.enter } }) == .open_search);
    try std.testing.expect(state.menuEvent(.{ .key_press = .{ .codepoint = 'c' } }) == .open_collection);
}

test "token paste is copied, masked and submitted as one field" {
    var state = try State.init(std.testing.allocator);
    defer state.deinit();
    const enter: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.enter } };
    try std.testing.expect(try state.setupEvent(enter) == .none);
    var bytes = "  example\r\n ".*;
    _ = try state.setupEvent(.{ .paste = &bytes });
    @memset(&bytes, 0);
    try std.testing.expectEqualStrings("example", (try state.setupEvent(enter)).submit_token);
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(56, 9);
    defer terminal.deinit();
    try state.viewSetup(&terminal.surface, display.Palette.init("blue"), true);
    try terminal.expectCellText(2, 5, "*");
    state.clearToken();
    try std.testing.expect(try state.setupEvent(enter) == .none);
}

test "menu selection animates the focused label while its shortcut keeps its own style" {
    var state = try State.init(std.testing.allocator);
    defer state.deinit();
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(48, 12);
    defer ts.deinit();
    try state.viewMenuAnimated(&ts.surface, display.Palette.init("blue"), true, "invert", 0);
    try std.testing.expect(ts.surface.readCell(13, 4).?.style.reverse);
    try std.testing.expect(!ts.surface.readCell(35, 4).?.style.reverse);
}
