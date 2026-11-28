//! Keeps each catalog alive while a game is open. Completion routing follows
//! the request kind even when the user is looking at another screen.
const std = @import("std");
const chasen = @import("chasen");
const collection = @import("../pages/collection.zig");
const hot = @import("../pages/hot.zig");
const search = @import("../pages/search.zig");
const Store = @import("../config.zig").Store;
const jobs = @import("../jobs.zig");
const Action = @import("../widgets/catalog.zig").Action;
const Palette = @import("display.zig").Palette;

pub const Kind = enum { search, hot, collection };
pub const Library = struct {
    kind: Kind = .search,
    search: search.State,
    hot: hot.State,
    collection: collection.State,

    pub fn init(a: std.mem.Allocator) !Library {
        var search_page = try search.State.init(a);
        errdefer search_page.deinit();
        var hot_page = try hot.State.init(a);
        errdefer hot_page.deinit();
        return .{ .search = search_page, .hot = hot_page, .collection = try collection.State.init(a) };
    }
    pub fn deinit(self: *Library) void {
        self.collection.deinit();
        self.hot.deinit();
        self.search.deinit();
    }
    pub fn enter(self: *Library, kind: Kind, store: *const Store) !Action {
        self.kind = kind;
        return switch (kind) {
            .search => self.search.enter(store),
            .collection => self.collection.enter(store),
            .hot => self.hot.enter(store),
        };
    }
    pub fn event(self: *Library, e: chasen.Event, store: *Store, io: std.Io) !Action {
        return switch (self.kind) {
            .search => self.search.event(e),
            .collection => self.collection.event(e, store, io),
            .hot => self.hot.event(e),
        };
    }
    pub fn accept(self: *Library, reply: jobs.Reply) !Action {
        return switch (reply.kind) {
            .search => self.search.accept(reply),
            .collection => self.collection.accept(reply),
            .hot, .stats => self.hot.accept(reply),
            else => {
                var unused = reply;
                unused.deinit();
                return .none;
            },
        };
    }
    pub fn loading(self: *const Library) bool {
        return switch (self.kind) {
            .search => self.search.pending.kind != null and self.search.screen == .results,
            .hot => self.hot.pending.kind == .hot,
            .collection => self.collection.screen == .loading,
        };
    }
    pub fn expectsVisible(self: *const Library, r: jobs.Reply) bool {
        const pending = switch (self.kind) {
            .hot => self.hot.pending,
            .search => self.search.pending,
            .collection => self.collection.pending,
        };
        return r.kind != .stats and pending.kind == r.kind and pending.generation == r.generation;
    }
    pub fn title(self: *const Library) []const u8 {
        return switch (self.kind) {
            .search => self.search.title(),
            .collection => self.collection.title(),
            .hot => self.hot.title(),
        };
    }
    pub fn allowsHelp(self: *const Library) bool {
        return switch (self.kind) {
            .search => self.search.allowsHelp(),
            .collection => self.collection.allowsHelp(),
            .hot => self.hot.allowsHelp(),
        };
    }
    pub fn view(self: *const Library, body: *chasen.Surface, palette: Palette, store: *const Store, frame: u64) !void {
        return switch (self.kind) {
            .search => self.search.view(body, palette, store, frame),
            .collection => self.collection.view(body, palette, store, frame),
            .hot => self.hot.view(body, palette, store, frame),
        };
    }
};
