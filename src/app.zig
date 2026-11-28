const std = @import("std");
const chasen = @import("chasen");
const Store = @import("config.zig").Store;
const entry = @import("pages/entry.zig");
const display = @import("shell/display.zig");
const jobs = @import("jobs.zig");
const Library = @import("shell/library.zig").Library;
const catalog = @import("widgets/catalog.zig");
const version = @import("options").version;

const Screen = enum { setup, menu, library };

pub const App = struct {
    store: *Store,
    screen: Screen,
    home: ?entry.State = null,
    help: bool = false,
    library: ?Library = null,
    tasks: jobs.Tasks(Msg) = .{},

    pub const Msg = union(enum) {
        pub const undelivered_policy = .deinit;
        input: chasen.Event,
        reply: jobs.Reply,

        pub fn deinitUndelivered(self: *Msg, _: std.mem.Allocator) void {
            if (self.* == .reply) self.reply.deinit();
        }
    };

    pub fn create(store: *Store) App {
        return .{ .store = store, .screen = if (store.token.len == 0) .setup else .menu };
    }

    pub fn init(self: *App, ctx: *chasen.Ctx(Msg)) !void {
        self.home = try entry.State.init(ctx.allocator());
        self.library = try Library.init(ctx.allocator());
    }

    pub fn deinit(self: *App, _: chasen.AppDeinitContext) void {
        if (self.library) |*page| page.deinit();
        if (self.home) |*home| home.deinit();
    }

    pub fn handleEvent(_: *const App, event: chasen.Event) ?Msg {
        return switch (event) {
            .key_press, .paste => .{ .input = event },
            else => null,
        };
    }

    pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        if (msg == .reply) {
            self.tasks.finish(&msg.reply);
            try self.receive(msg.reply, ctx);
            return;
        }
        const event = msg.input;
        if (self.help) {
            if (event == .key_press) self.help = false;
            return;
        }
        if (self.allowsHelp() and event == .key_press and event.key_press.codepoint == '?') {
            self.help = true;
            return;
        }
        if (self.screen == .library) return self.apply(try self.library.?.event(event, self.store, ctx.io()), ctx);
        const action = switch (self.screen) {
            .library => unreachable,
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
            .open_search => {
                self.screen = .library;
                try self.apply(try self.library.?.enter(.search, self.store), ctx);
            },
            .none, .open_hot, .open_collection, .open_settings => {},
        }
    }

    fn apply(self: *App, action: catalog.Action, ctx: *chasen.Ctx(Msg)) anyerror!void {
        switch (action) {
            .none, .detail => {},
            .menu => self.screen = .menu,
            .quit => ctx.quit(),
            .request => |r| self.tasks.start(ctx, self.store.token, r.query, r.generation) catch |err|
                try self.receive(jobs.Reply.failed(ctx.allocator(), r.query, r.generation, err), ctx),
        }
    }
    fn receive(self: *App, reply: jobs.Reply, ctx: *chasen.Ctx(Msg)) !void {
        try self.apply(try self.library.?.accept(reply), ctx);
    }
    fn allowsHelp(self: *const App) bool {
        return switch (self.screen) {
            .menu => true,
            .setup => false,
            .library => self.library.?.allowsHelp(),
        };
    }
    fn title(self: *const App) []const u8 {
        return switch (self.screen) {
            .setup => "setup token",
            .menu => "main menu",
            .library => self.library.?.title(),
        };
    }
    pub fn view(self: *const App, surface: *chasen.Surface) !void {
        const palette = display.Palette.init(self.store.theme);
        var body = display.frame(surface, palette, self.store.border, "BoardGameGeek");
        switch (self.screen) {
            .library => try self.library.?.view(&body, palette, self.store, 0),
            .setup => try self.home.?.viewSetup(&body, palette, self.store.path != null),
            .menu => try self.home.?.viewMenu(&body, palette, self.store.token.len != 0),
        }
        try display.status(surface, version, self.title(), if (self.help) "any key: close" else if (self.allowsHelp()) "?: help" else "");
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
    }) |event| try app.update(app.handleEvent(event).?, &tc.ctx);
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
