//! A picker holds only the highlighted choice. Text inputs own their draft
//! until Enter saves it or Escape discards it.
const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const config = @import("../config.zig");
const display = @import("../shell/display.zig");
const motion = @import("../shell/motion.zig");
const Field = @import("settings/fields.zig").Field;
const picker_mod = @import("settings/picker.zig");
const Picker = picker_mod.Picker;

pub const Action = enum { none, menu, quit, help };

const Editor = union(enum) {
    text: ui.TextInput,
    secret: ui.PasswordInput,

    fn deinit(self: *Editor) void {
        switch (self.*) {
            inline else => |*widget| widget.deinit(),
        }
    }

    fn view(self: *const Editor, surface: *chasen.Surface) void {
        switch (self.*) {
            inline else => |*widget| widget.view(surface, .{}),
        }
    }
};

pub const State = struct {
    allocator: std.mem.Allocator,
    field: Field = .theme,
    mode: union(enum) { browse, picker: Picker, edit: Editor } = .browse,
    notice: []const u8 = "",

    pub fn init(a: std.mem.Allocator) !State {
        return .{ .allocator = a };
    }

    pub fn deinit(self: *State) void {
        self.close();
        self.* = undefined;
    }

    fn close(self: *State) void {
        if (self.mode == .edit) self.mode.edit.deinit();
        self.mode = .browse;
        self.notice = "";
    }

    pub fn open(self: *State) void {
        self.close();
    }

    pub fn browsing(self: *const State) bool {
        return self.mode == .browse;
    }

    pub fn effective(self: *const State, store: *const config.Store, field: config.TextField) []const u8 {
        if (self.mode == .picker and self.mode.picker.field.textKey() == field) return self.mode.picker.value();
        return switch (field) {
            inline else => |f| @field(store, @tagName(f)),
        };
    }

    pub fn needsFrames(self: *const State, store: *const config.Store) bool {
        if (self.mode == .picker and self.field == .transition and !std.mem.eql(u8, self.mode.picker.value(), "none")) return true;
        return motion.selectionNeedsFrames(self.effective(store, .selection));
    }

    pub fn event(self: *State, ev: chasen.Event, store: *config.Store, io: std.Io, frame: u64) !Action {
        const escape = ev == .key_press and ev.key_press.matches(chasen.Key.escape, .{});
        if (escape and !self.browsing()) {
            self.close();
            return .none;
        }
        if (self.mode == .edit) {
            switch (self.mode.edit) {
                inline else => |*input| switch (try input.applyEvent(ev)) {
                    .ignored => {},
                    .handled => if (ev == .key_press) {
                        self.notice = "";
                    },
                    .submit => {
                        const text = std.mem.trim(u8, input.text(), " \t\r\n");
                        const keep_token = self.field == .token and text.len == 0;
                        if (keep_token or try self.save(store, io, text)) self.close();
                    },
                },
            }
            return .none;
        }
        if (ev != .key_press) return .none;
        const key = ev.key_press;
        self.notice = "";
        switch (self.mode) {
            .edit => unreachable,
            .picker => |*picker| {
                if (key.matches(chasen.Key.enter, .{})) {
                    if (try self.save(store, io, picker.value())) self.close();
                } else picker.move(key, frame);
            },
            .browse => {
                if (escape or key.matches('q', .{})) return .quit;
                if (key.matches('m', .{})) return .menu;
                if (key.matches('?', .{})) return .help;
                const i: usize = @backingInt(self.field);
                if (key.matches('j', .{}) or key.matches(chasen.Key.down, .{})) {
                    self.field = Field.all[@min(i + 1, Field.all.len - 1)];
                } else if (key.matches('k', .{}) or key.matches(chasen.Key.up, .{})) {
                    self.field = Field.all[i -| 1];
                } else if (key.matches(chasen.Key.enter, .{})) try self.activate(store, io, frame);
            },
        }
        return .none;
    }

    fn activate(self: *State, store: *config.Store, io: std.Io, frame: u64) !void {
        switch (self.field) {
            .path => {},
            .show_images => _ = try self.save(store, io, ""),
            .image_protocol => {
                const options = config.choices(.image_protocol);
                const next = (picker_mod.choiceIndex(options, store.image_protocol) + 1) % options.len;
                _ = try self.save(store, io, options[next]);
            },
            .token => {
                const secret = try ui.PasswordInput.init(self.allocator, .{
                    .placeholder = "Enter API token",
                });
                self.mode = .{ .edit = .{ .secret = secret } };
            },
            .username, .list_width, .thread_width, .detail_width => {
                var buf: [5]u8 = undefined;
                const value = switch (self.field) {
                    .username => store.username,
                    .list_width => try std.fmt.bufPrint(&buf, "{d}", .{store.list_width}),
                    .thread_width => try std.fmt.bufPrint(&buf, "{d}", .{store.thread_width}),
                    .detail_width => try std.fmt.bufPrint(&buf, "{d}", .{store.detail_width}),
                    else => unreachable,
                };
                self.mode = .{ .edit = .{ .text = try ui.TextInput.init(self.allocator, .{
                    .value = value,
                    .placeholder = if (self.field == .username) "Enter BGG username" else "Enter width (20-240)",
                }) } };
            },
            else => self.mode = .{ .picker = Picker.init(self.field, self.effective(store, self.field.textKey()), frame) },
        }
    }

    /// Stage just the edited value. A failed atomic write keeps both the draft
    /// and the previously committed preferences intact.
    fn save(self: *State, store: *config.Store, io: std.Io, text: []const u8) !bool {
        var next = store.*;
        switch (self.field) {
            .show_images => next.show_images = !store.show_images,
            .list_width, .thread_width, .detail_width => {
                const width = std.fmt.parseInt(u16, text, 10) catch 0;
                if (width < 20 or width > 240) {
                    self.notice = "Enter a width from 20 to 240";
                    return false;
                }
                switch (self.field) {
                    inline .list_width, .thread_width, .detail_width => |f| @field(next, @tagName(f)) = width,
                    else => unreachable,
                }
            },
            .path => unreachable,
            else => {
                if (self.field == .username) next.username = "";
                if (self.field == .token) {
                    next.token = "";
                    next.disk_token = null;
                }
                next.setText(self.field.textKey(), text) catch |err| switch (err) {
                    error.InvalidConfig => {
                        self.notice = "Invalid value";
                        return false;
                    },
                    error.OutOfMemory => return err,
                };
            },
        }
        next.save(io) catch |err| {
            if (self.field == .username) next.allocator.free(next.username);
            if (self.field == .token) next.allocator.free(next.token);
            if (err == error.Canceled) return err;
            self.notice = "Unable to save settings";
            return false;
        };
        if (self.field == .username) store.allocator.free(store.username);
        if (self.field == .token) {
            store.allocator.free(store.token);
            if (store.disk_token) |old| store.allocator.free(old);
        }
        store.* = next;
        return true;
    }

    pub fn view(self: *const State, body: *chasen.Surface, store: *const config.Store, p: display.Palette, frame: u64) !void {
        var area = display.center(body, 72, 27);
        const height = area.size().height;
        if (self.mode != .edit) area.hideCursor();
        _ = area.borrowTextAt(.{ .col = 0, .row = 0 }, "Settings", p.title);
        var y: u16 = 2;
        for (Field.all) |field| {
            if (field.section()) |heading| {
                if (field != .theme) y += 1;
                if (y >= height) return;
                _ = area.borrowTextAt(.{ .col = 0, .row = y }, heading, p.muted);
                y += 1;
            }
            if (y >= height) return;
            try self.drawRow(&area, y, field, store, p, frame);
            y += 1;
        }
        if (y + 1 < height) {
            _ = area.borrowTextAt(
                .{ .col = 0, .row = y + 1 },
                try self.hints(area.frameAllocator()),
                p.subtle,
            );
        }
        if (self.mode == .picker) self.mode.picker.view(&area, p, frame);
    }

    fn drawRow(self: *const State, area: *chasen.Surface, y: u16, field: Field, store: *const config.Store, p: display.Palette, frame: u64) !void {
        const focused = self.field == field;
        const label = if (field == .path) store.path orelse "(unknown)" else field.label();
        _ = area.borrowTextAt(
            .{ .col = 0, .row = y },
            if (focused) "> " else "  ",
            .{ .dim = !focused },
        );
        if (focused) {
            motion.focus(area, 2, y, label, p.focus, self.effective(store, .selection), frame);
        } else _ = area.borrowTextAt(.{ .col = 2, .row = y }, label, .{});
        if (field == .path) return;
        const col = field.valueColumn();
        _ = area.borrowTextAt(.{ .col = col - 2, .row = y }, ":", .{});
        if (focused and self.mode == .edit) {
            var input = area.child(.{ .col = col, .row = y, .width = area.size().width -| col, .height = 1 });
            self.mode.edit.view(&input);
            return;
        }
        const text = if (focused and self.mode == .picker) self.mode.picker.value() else try field.display(area.frameAllocator(), store);
        if (field.bracketed()) {
            _ = area.borrowTextAt(.{ .col = col, .row = y }, "[", .{});
            _ = area.borrowTextAt(.{ .col = col + 1, .row = y }, text, .{});
            _ = area.borrowTextAt(
                .{ .col = col + 1 + chasen.text.displayWidth(text), .row = y },
                "]",
                .{},
            );
        } else _ = area.borrowTextAt(.{ .col = col, .row = y }, text, .{});
    }

    fn hints(self: *const State, a: std.mem.Allocator) ![]const u8 {
        if (self.notice.len != 0) return self.notice;
        return switch (self.mode) {
            .edit => "Enter: Save  Esc: Cancel",
            .picker => if (self.field == .transition) "h/l ←/→: Column  j/k ↑/↓: Choose  Enter: Save  Esc: Cancel" else "j/k ↑/↓: Choose  Enter: Save  Esc: Cancel",
            .browse => switch (self.field) {
                .path => "j/k ↑/↓: Navigate  m: Menu  Esc/q: Quit",
                .show_images => "j/k ↑/↓: Navigate  Enter: Toggle Images  m: Menu  Esc/q: Quit",
                else => std.fmt.allocPrint(a, "j/k ↑/↓: Navigate  Enter: {s} {s}  m: Menu  Esc/q: Quit", .{
                    if (self.field.bracketed()) @as([]const u8, "Change") else "Edit",
                    if (self.field == .username) "Username" else self.field.label(),
                }),
            },
        };
    }
};

fn press(state: *State, store: *config.Store, key: u21) !Action {
    const bytes = [_]u8{@truncate(key)};
    return state.event(.{ .key_press = .{ .codepoint = key, .text = if (key >= 32 and key < 127) &bytes else null } }, store, std.testing.io, 0);
}

test "picker previews current option without changing committed settings and consumes shortcuts" {
    var store = config.Store.defaults(std.testing.allocator);
    defer store.deinit();
    var settings = try State.init(std.testing.allocator);
    defer settings.deinit();
    _ = try press(&settings, &store, chasen.Key.enter);
    _ = try press(&settings, &store, 'j');
    try std.testing.expectEqualStrings("blue", settings.effective(&store, .theme));
    try std.testing.expectEqualStrings("default", store.theme);
    try std.testing.expectEqual(Action.none, try press(&settings, &store, '?'));
    try std.testing.expectEqual(Action.none, try press(&settings, &store, 'q'));
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(116, 31);
    defer terminal.deinit();
    try settings.view(&terminal.surface, &store, display.Palette.init("blue"), 0);
    try terminal.expectCellText(.{ .col = 22, .row = 2 }, "S");
    try terminal.expectCellText(.{ .col = 47, .row = 11 }, "*");
    try terminal.expectCellText(.{ .col = 45, .row = 12 }, ">");
    _ = try press(&settings, &store, chasen.Key.escape);
    try std.testing.expectEqualStrings("default", settings.effective(&store, .theme));
    _ = try press(&settings, &store, chasen.Key.enter);
    _ = try press(&settings, &store, 'j');
    _ = try press(&settings, &store, chasen.Key.enter);
    try std.testing.expectEqualStrings("blue", store.theme);
    try std.testing.expectEqual(Action.menu, try press(&settings, &store, 'm'));
}

test "text drafts survive invalid widths and consume help and menu keys" {
    var store = config.Store.defaults(std.testing.allocator);
    defer store.deinit();
    try store.setText(.username, "🔧");
    var state = try State.init(std.testing.allocator);
    defer state.deinit();
    for (0..8) |_| _ = try press(&state, &store, 'j');
    _ = try press(&state, &store, chasen.Key.enter);
    _ = try press(&state, &store, chasen.Key.backspace);
    _ = try press(&state, &store, chasen.Key.backspace);
    _ = try press(&state, &store, '1');
    _ = try press(&state, &store, chasen.Key.enter);
    try std.testing.expect(!state.browsing());
    try std.testing.expectEqual(@as(u16, 40), store.list_width);
    _ = try state.event(.{ .key_press = .{
        .codepoint = chasen.Key.multicodepoint,
        .text = "23",
    } }, &store, std.testing.io, 0);
    _ = try press(&state, &store, chasen.Key.enter);
    try std.testing.expectEqual(@as(u16, 123), store.list_width);
    for (0..3) |_| _ = try press(&state, &store, 'j');
    _ = try press(&state, &store, chasen.Key.enter);
    _ = try press(&state, &store, chasen.Key.home);
    _ = try state.event(.{ .paste = "Café👩\t\u{200d}🚀" }, &store, std.testing.io, 5);
    _ = try press(&state, &store, '?');
    _ = try press(&state, &store, 'm');
    _ = try press(&state, &store, chasen.Key.enter);
    try std.testing.expectEqualStrings("Café👩‍🚀?m🔧", store.username);
}

test "settings masks the token draft and preserves the credential on cancel or empty submit" {
    var store = config.Store.defaults(std.testing.allocator);
    defer store.deinit();
    try store.setToken("fixture");
    var state = try State.init(std.testing.allocator);
    defer state.deinit();
    state.field = .token;
    _ = try press(&state, &store, chasen.Key.enter);
    _ = try state.event(.{ .key_press = .{
        .codepoint = chasen.Key.multicodepoint,
        .text = "draft\u{301}👩‍🚀",
    } }, &store, std.testing.io, 0);
    var field: chasen.testing.TestSurface = undefined;
    try field.init(9, 1);
    defer field.deinit();
    state.mode.edit.view(&field.surface);
    try field.expectSnapshot("******   ");
    _ = try press(&state, &store, chasen.Key.escape);
    try std.testing.expectEqualStrings("fixture", store.token);
    _ = try press(&state, &store, chasen.Key.enter);
    _ = try press(&state, &store, chasen.Key.enter);
    try std.testing.expect(state.browsing());
    try std.testing.expectEqualStrings("fixture", store.token);
}

test "settings cannot commit a draft if saving fails" {
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    try dir.dir.writeFile(std.testing.io, .{ .sub_path = "file", .data = "not a directory" });
    const a = std.testing.allocator;
    const partial = try dir.dir.realPathFileAlloc(std.testing.io, "file", a);
    defer a.free(partial);
    var store = config.Store.defaults(a);
    defer store.deinit();
    store.path = try std.Io.Dir.path.join(a, &.{ partial, "settings.toml" });
    try store.setToken("old-token");
    var state = try State.init(a);
    defer state.deinit();
    state.field = .token;
    _ = try press(&state, &store, chasen.Key.enter);
    _ = try state.event(.{ .paste = "new-token" }, &store, std.testing.io, 0);
    _ = try press(&state, &store, chasen.Key.enter);
    try std.testing.expectEqualStrings("old-token", store.token);
    try std.testing.expect(!state.browsing());
    try std.testing.expectEqualStrings("Unable to save settings", state.notice);
}
