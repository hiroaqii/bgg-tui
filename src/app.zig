const std = @import("std");
const chasen = @import("chasen");
const Store = @import("config.zig").Store;
const entry = @import("pages/entry.zig");
const display = @import("shell/display.zig");
const detail = @import("pages/detail.zig");
const browser = @import("shell/browser.zig");
const jobs = @import("jobs.zig");
const Library = @import("shell/library.zig").Library;
const catalog = @import("widgets/catalog.zig");
const version = @import("options").version;

const Screen = enum { setup, menu, library, detail };

pub const App = struct {
    store: *Store,
    screen: Screen,
    home: ?entry.State = null,
    help: bool = false,
    library: ?Library = null,
    detail_page: ?detail.State = null,
    tasks: jobs.Tasks(Msg) = .{},

    pub const Msg = union(enum) {
        pub const undelivered_policy = .deinit;
        input: chasen.Event,
        reply: jobs.Reply,
        browser: browser.Result,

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
        self.detail_page = detail.State.init(ctx.allocator());
    }

    pub fn deinit(self: *App, _: chasen.AppDeinitContext) void {
        if (self.detail_page) |*page| page.deinit();
        if (self.library) |*page| page.deinit();
        if (self.home) |*home| home.deinit();
    }

    pub fn handleEvent(_: *const App, event: chasen.Event) ?Msg {
        return switch (event) {
            .key_press, .paste, .winsize => .{ .input = event },
            else => null,
        };
    }

    pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        if (msg == .reply) {
            self.tasks.finish(&msg.reply);
            try self.receive(msg.reply, ctx);
            return;
        }
        if (msg == .browser) {
            const result = msg.browser;
            if (result.target.page == .boardgame and result.target.generation == self.detail_page.?.browser_generation and result.target.id == self.detail_page.?.id)
                self.detail_page.?.open_failed = !result.ok;
            return;
        }
        const event = msg.input;
        if (event == .winsize) {
            self.detail_page.?.dimensions = .{ .width = event.winsize.cols, .height = event.winsize.rows };
            try self.detail_page.?.reflow(self.store);
            return;
        }
        if (self.help) {
            if (event == .key_press) self.help = false;
            return;
        }
        if (self.allowsHelp() and event == .key_press and event.key_press.codepoint == '?') {
            self.help = true;
            return;
        }
        if (self.screen == .library) return self.apply(try self.library.?.event(event, self.store, ctx.io()), ctx);
        if (self.screen == .detail) {
            const page = &self.detail_page.?;
            switch (page.event(event, self.store)) {
                .none, .forums => {},
                .back => self.screen = .library,
                .menu => self.screen = .menu,
                .quit => ctx.quit(),
                .open_browser => {
                    page.browser_generation += 1;
                    page.open_failed = false;
                    browser.open(Msg, ctx, .{ .page = .boardgame, .id = page.id, .generation = page.browser_generation }) catch {
                        page.open_failed = true;
                    };
                },
            }
            return;
        }
        const action = switch (self.screen) {
            .detail, .library => unreachable,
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
            .open_search, .open_hot, .open_collection => {
                self.screen = .library;
                try self.apply(try self.library.?.enter(switch (action) {
                    .open_hot => .hot,
                    .open_collection => .collection,
                    .open_search => .search,
                    else => unreachable,
                }, self.store), ctx);
            },
            .none, .open_settings => {},
        }
    }

    fn apply(self: *App, action: catalog.Action, ctx: *chasen.Ctx(Msg)) anyerror!void {
        switch (action) {
            .none => {},
            .detail => |id| {
                self.screen = .detail;
                const page = &self.detail_page.?;
                page.open(id);
                try self.apply(.{ .request = .{ .query = .{ .detail = id }, .generation = page.generation } }, ctx);
            },
            .menu => self.screen = .menu,
            .quit => ctx.quit(),
            .request => |r| self.tasks.start(ctx, self.store.token, r.query, r.generation) catch |err|
                try self.receive(jobs.Reply.failed(ctx.allocator(), r.query, r.generation, err), ctx),
        }
    }
    fn receive(self: *App, reply: jobs.Reply, ctx: *chasen.Ctx(Msg)) !void {
        if (reply.kind == .detail) return self.detail_page.?.accept(reply, self.store);
        try self.apply(try self.library.?.accept(reply), ctx);
    }
    fn allowsHelp(self: *const App) bool {
        return switch (self.screen) {
            .menu, .detail => true,
            .setup => false,
            .library => self.library.?.allowsHelp(),
        };
    }
    fn title(self: *const App) []const u8 {
        return switch (self.screen) {
            .setup => "setup token",
            .menu => "main menu",
            .detail => "game detail",
            .library => self.library.?.title(),
        };
    }
    pub fn view(self: *const App, surface: *chasen.Surface) !void {
        const palette = display.Palette.init(self.store.theme);
        var body = display.frame(surface, palette, self.store.border, "BoardGameGeek");
        switch (self.screen) {
            .detail => try self.detail_page.?.view(&body, palette, self.store),
            .library => try self.library.?.view(&body, palette, self.store, 0),
            .setup => try self.home.?.viewSetup(&body, palette, self.store.path != null),
            .menu => try self.home.?.viewMenu(&body, palette, self.store.token.len != 0),
        }
        try display.status(surface, version, self.title(), if (self.help) "any key: close" else if (self.allowsHelp()) "?: help" else "");
        if (self.help) try entry.help(surface, palette, self.store.border, version);
    }
};
