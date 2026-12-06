const std = @import("std");
const chasen = @import("chasen");
const Store = @import("config.zig").Store;
const covers = @import("covers/root.zig");
const Art = @import("shell/art.zig").Source;
const settings = @import("pages/settings.zig");
const motion = @import("shell/motion.zig");
const entry = @import("pages/entry.zig");
const display = @import("shell/display.zig");
const Reader = @import("shell/reading.zig").Reader;
const browser = @import("shell/browser.zig");
const jobs = @import("jobs.zig");
const Library = @import("shell/library.zig").Library;
const catalog = @import("widgets/catalog.zig");
const version = @import("options").version;

const Screen = enum { setup, menu, library, reader, settings };

pub const App = struct {
    store: *Store,
    screen: Screen,
    home: ?entry.State = null,
    help: bool = false,
    settings_page: ?settings.State = null,
    transition: motion.State = .{},
    frame: u64 = 0,
    env: ?*const std.process.Environ.Map = null,
    covers: ?covers.Controller(Msg) = null,
    library: ?Library = null,
    reader: ?Reader = null,
    tasks: jobs.Tasks(Msg) = .{},

    pub const Msg = union(enum) {
        pub const undelivered_policy = .deinit;
        /// The app consumes borrowed key and paste text only during the synchronous update.
        input: chasen.Event,
        reply: jobs.Reply,
        browser: browser.Result,
        cover: covers.Msg,

        pub fn deinitUndelivered(self: *Msg, a: std.mem.Allocator) void {
            switch (self.*) {
                .reply => |*r| r.deinit(),
                .cover => |*c| c.deinit(a),
                else => {},
            }
        }
    };

    pub fn create(store: *Store) App {
        return .{ .store = store, .screen = if (store.token.len == 0) .setup else .menu };
    }

    pub fn init(self: *App, ctx: *chasen.Ctx(Msg)) !void {
        self.home = try entry.State.init(ctx.allocator());
        self.library = try Library.init(ctx.allocator());
        self.reader = Reader.init(ctx.allocator());
        self.settings_page = try settings.State.init(ctx.allocator());
        self.covers = try covers.Controller(Msg).init(ctx.allocator(), self.env);
        if (self.needsFrames()) ctx.frame().request();
    }

    pub fn deinit(self: *App, _: chasen.AppDeinitContext) void {
        if (self.covers) |*art| art.deinit();
        if (self.settings_page) |*page| page.deinit();
        if (self.reader) |*page| page.deinit();
        if (self.library) |*page| page.deinit();
        if (self.home) |*home| home.deinit();
    }

    pub fn handleEvent(_: *const App, event: chasen.Event) ?Msg {
        return switch (event) {
            .key_press, .paste, .winsize, .frame => .{ .input = event },
            else => null,
        };
    }

    pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        const previous = self.location();
        const reveal = msg == .reply and msg.reply.data != null and self.expectsVisible(msg.reply);
        switch (msg) {
            .reply => |r| {
                self.tasks.finish(&r);
                try self.receive(r, ctx);
            },
            .cover => |art| try self.covers.?.update(art, ctx),
            .browser => |result| self.reader.?.browserResult(result),
            .input => |event| if (event == .frame) {
                self.frame = event.frame.index;
                self.transition.step();
                try self.covers.?.tick(ctx, 1);
            } else try self.input(event, ctx),
        }
        if (reveal or !std.mem.eql(u8, previous, self.location())) self.transition.start(self.store.transition, self.frame);
        try self.covers.?.sync(ctx, self.artSource().candidate(self.reader.?.detail.dimensions, self.store), self.transition.active());
        if (self.needsFrames()) ctx.frame().request();
    }

    fn needsFrames(self: *const App) bool {
        if (self.covers) |*art| if (art.needsFrames()) return true;
        if (self.help) return false;
        if (self.transition.active()) return true;
        if (self.screen == .library and self.library.?.loading()) return true;
        if (self.screen == .settings) return self.settings_page.?.needsFrames(self.store);
        return (self.screen == .menu or self.screen == .library or (self.screen == .reader and self.reader.?.in_forums)) and motion.selectionNeedsFrames(self.store.selection);
    }

    fn expectsVisible(self: *const App, reply: jobs.Reply) bool {
        return switch (self.screen) {
            .library => self.library.?.expectsVisible(reply),
            .reader => self.reader.?.expectsVisible(reply),
            else => false,
        };
    }

    fn input(self: *App, event: chasen.Event, ctx: *chasen.Ctx(Msg)) !void {
        if (event == .winsize) {
            try self.reader.?.resize(.{ .width = event.winsize.cols, .height = event.winsize.rows }, self.store);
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
        if (self.screen == .settings) {
            switch (try self.settings_page.?.event(event, self.store, ctx.io(), self.frame)) {
                .none => {},
                .quit => ctx.quit(),
                .help => self.help = true,
                .menu => {
                    self.screen = .menu;
                    try self.reader.?.resize(self.reader.?.detail.dimensions, self.store);
                },
            }
            return;
        }
        if (self.screen == .library) return self.apply(try self.library.?.event(event, self.store, ctx.io()), ctx);
        if (self.screen == .reader) {
            switch (try self.reader.?.event(event, self.store, Msg, ctx)) {
                .none => {},
                .library => self.screen = .library,
                .menu => self.screen = .menu,
                .quit => ctx.quit(),
                .request => |r| try self.apply(.{ .request = .{ .query = r.query, .generation = r.generation } }, ctx),
            }
            return;
        }
        const action = switch (self.screen) {
            .reader, .library, .settings => unreachable,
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
            .open_settings => {
                self.settings_page.?.open();
                self.screen = .settings;
            },
            .none => {},
        }
    }

    fn apply(self: *App, action: catalog.Action, ctx: *chasen.Ctx(Msg)) anyerror!void {
        switch (action) {
            .none => {},
            .detail => |id| {
                self.screen = .reader;
                const r = self.reader.?.open(id).request;
                try self.apply(.{ .request = .{ .query = r.query, .generation = r.generation } }, ctx);
            },
            .menu => self.screen = .menu,
            .quit => ctx.quit(),
            .request => |r| self.tasks.start(ctx, self.store.token, r.query, r.generation) catch |err|
                try self.receive(jobs.Reply.failed(ctx.allocator(), r.query, r.generation, err), ctx),
        }
    }
    fn receive(self: *App, reply: jobs.Reply, ctx: *chasen.Ctx(Msg)) !void {
        switch (reply.kind) {
            .detail, .forums, .topics, .thread => try self.reader.?.accept(reply, self.store),
            else => try self.apply(try self.library.?.accept(reply), ctx),
        }
    }
    fn allowsHelp(self: *const App) bool {
        return switch (self.screen) {
            .menu, .reader => true,
            .setup => false,
            .settings => self.settings_page.?.browsing(),
            .library => self.library.?.allowsHelp(),
        };
    }
    fn artSource(self: *const App) Art {
        if (self.help) return .none;
        return switch (self.screen) {
            .library => Art.catalog(&self.library.?),
            .reader => if (!self.reader.?.in_forums) .{ .detail = &self.reader.?.detail } else .none,
            else => .none,
        };
    }
    fn location(self: *const App) []const u8 {
        if (self.screen == .reader and self.reader.?.in_forums) return @tagName(self.reader.?.discussions.screen);
        return self.title();
    }
    fn title(self: *const App) []const u8 {
        return switch (self.screen) {
            .setup => "setup token",
            .settings => "settings",
            .menu => "main menu",
            .reader => self.reader.?.title(),
            .library => self.library.?.title(),
        };
    }
    pub fn view(self: *const App, surface: *chasen.Surface) !void {
        const custom = if (self.screen == .settings) self.settings_page else null;
        const palette = display.Palette.init(if (custom) |page| page.effective(self.store, .theme) else self.store.theme);
        const border = if (custom) |page| page.effective(self.store, .border) else self.store.border;
        var body = display.frame(surface, palette, border, "BoardGameGeek");
        switch (self.screen) {
            .settings => try self.settings_page.?.view(&body, self.store, palette, self.frame),
            .reader => try self.reader.?.view(&body, palette, self.store, self.frame),
            .library => try self.library.?.view(&body, palette, self.store, self.frame),
            .setup => try self.home.?.viewSetup(&body, palette, self.store.path != null),
            .menu => try self.home.?.viewMenuAnimated(&body, palette, self.store.token.len != 0, self.store.selection, self.frame),
        }
        try self.artSource().view(&self.covers.?, &body, palette, border, self.store);
        try display.status(surface, version, self.title(), if (self.help) "any key: close" else if (self.allowsHelp()) "?: help" else "");
        self.transition.draw(surface);
        if (self.help) try entry.help(surface, palette, border, version);
    }
};
