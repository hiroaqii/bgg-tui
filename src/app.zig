const std = @import("std");
const chasen = @import("chasen");
const Store = @import("config.zig").Store;
const entry = @import("pages/entry.zig");
const display = @import("shell/display.zig");
const version = @import("options").version;

const Screen = enum {
    setup,
    menu,

    fn title(self: Screen) []const u8 {
        return switch (self) {
            .setup => "setup token",
            .menu => "main menu",
        };
    }
};

pub const App = struct {
    store: *Store,
    screen: Screen,
    home: ?entry.State = null,
    help: bool = false,

    pub const Msg = union(enum) {
        pub const undelivered_policy = .plain;
        input: chasen.Event,
    };

    pub fn create(store: *Store) App {
        return .{ .store = store, .screen = if (store.token.len == 0) .setup else .menu };
    }

    pub fn init(self: *App, ctx: *chasen.Ctx(Msg)) !void {
        self.home = try entry.State.init(ctx.allocator());
    }

    pub fn deinit(self: *App, _: chasen.AppDeinitContext) void {
        if (self.home) |*home| home.deinit();
    }

    pub fn handleEvent(_: *const App, event: chasen.Event) ?Msg {
        return switch (event) {
            .key_press, .paste => .{ .input = event },
            else => null,
        };
    }

    pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        const event = msg.input;
        if (self.help) {
            if (event == .key_press) self.help = false;
            return;
        }
        if (self.screen == .menu and event == .key_press and event.key_press.codepoint == '?') {
            self.help = true;
            return;
        }
        const action = switch (self.screen) {
            .menu => self.home.?.menuEvent(event),
            .setup => try self.home.?.setupEvent(event),
        };
        switch (action) {
            .quit => ctx.quit(),
            .submit_token => |value| {
                self.store.saveToken(ctx.io(), value) catch |err| {
                    self.home.?.save_error = err;
                    return;
                };
                self.home.?.save_error = null;
                self.home.?.clearToken();
                self.screen = .menu;
            },
            .none, .open_hot, .open_search, .open_collection, .open_settings => {},
        }
    }

    pub fn view(self: *const App, surface: *chasen.Surface) !void {
        const palette = display.Palette.init(self.store.theme);
        var body = display.frame(surface, palette, self.store.border, "BoardGameGeek");
        switch (self.screen) {
            .setup => try self.home.?.viewSetup(&body, palette, self.store.path != null),
            .menu => try self.home.?.viewMenu(&body, palette, self.store.token.len != 0),
        }
        try display.status(surface, version, self.screen.title(), if (self.help) "any key: close" else if (self.screen == .menu) "?: help" else "");
        if (self.help) try entry.help(surface, palette, self.store.border, version);
    }
};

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
