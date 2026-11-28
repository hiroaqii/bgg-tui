//! Navigation within one selected game. A catalog stays alive while the reader
//! holds the detail, forum and thread selections.
const std = @import("std");
const chasen = @import("chasen");
const Store = @import("../config.zig").Store;
const GameDetail = @import("../pages/detail.zig").State;
const forums = @import("../pages/forums.zig");
const browser = @import("browser.zig");
const jobs = @import("../jobs.zig");
const Palette = @import("display.zig").Palette;
const Query = @import("../bgg/types.zig").Query;

pub const Action = union(enum) {
    none,
    library,
    menu,
    quit,
    request: struct { query: Query, generation: u64 },
};
pub const Reader = struct {
    detail: GameDetail,
    discussions: forums.State,
    in_forums: bool = false,

    pub fn init(a: std.mem.Allocator) Reader {
        return .{ .detail = GameDetail.init(a), .discussions = forums.State.init(a) };
    }
    pub fn deinit(self: *Reader) void {
        self.discussions.deinit();
        self.detail.deinit();
    }
    pub fn open(self: *Reader, id: u32) Action {
        self.in_forums = false;
        self.detail.open(id);
        return .{ .request = .{ .query = .{ .detail = id }, .generation = self.detail.generation } };
    }
    pub fn resize(self: *Reader, size: chasen.Size, store: *const Store) !void {
        self.detail.dimensions = size;
        try self.detail.reflow(store);
        try self.discussions.resize(size, store);
    }
    pub fn accept(self: *Reader, reply: jobs.Reply, store: *const Store) !void {
        if (reply.kind == .detail) return self.detail.accept(reply, store);
        _ = try self.discussions.accept(reply, store);
    }
    pub fn event(self: *Reader, e: chasen.Event, store: *const Store, comptime Msg: type, ctx: *chasen.Ctx(Msg)) !Action {
        const next = if (self.in_forums) try self.discussions.event(e, store) else switch (self.detail.event(e, store)) {
            .none => return .none,
            .back => return .library,
            .menu => return .menu,
            .quit => return .quit,
            .forums => blk: {
                self.in_forums = true;
                break :blk try self.discussions.open(self.detail.game().?, ctx.io());
            },
            .open_browser => {
                self.detail.browser_generation += 1;
                self.detail.open_failed = false;
                browser.open(Msg, ctx, .{ .page = .boardgame, .id = self.detail.id, .generation = self.detail.browser_generation }) catch {
                    self.detail.open_failed = true;
                };
                return .none;
            },
        };
        return switch (next) {
            .none => .none,
            .menu => .menu,
            .quit => .quit,
            .detail => blk: {
                self.in_forums = false;
                break :blk .none;
            },
            .request => |r| .{ .request = .{ .generation = r.generation, .query = r.query } },
            .open_browser => |t| blk: {
                browser.open(Msg, ctx, .{ .page = .thread, .id = t.id, .generation = t.generation }) catch self.discussions.browserFailed(t.id, t.generation);
                break :blk .none;
            },
        };
    }
    pub fn browserResult(self: *Reader, result: browser.Result) void {
        const t = result.target;
        switch (t.page) {
            .boardgame => if (t.id == self.detail.id and t.generation == self.detail.browser_generation) {
                self.detail.open_failed = !result.ok;
            },
            .thread => if (!result.ok) self.discussions.browserFailed(t.id, t.generation),
        }
    }
    pub fn expectsVisible(self: *const Reader, r: jobs.Reply) bool {
        if (!self.in_forums) return r.kind == .detail and r.generation == self.detail.generation;
        return self.discussions.pending == r.kind and self.discussions.generation == r.generation;
    }
    pub fn title(self: *const Reader) []const u8 {
        return if (self.in_forums) self.discussions.title() else "game detail";
    }
    pub fn view(self: *const Reader, body: *chasen.Surface, p: Palette, store: *const Store, frame: u64) !void {
        if (self.in_forums) return self.discussions.view(body, p, store, frame);
        try self.detail.view(body, p, store);
    }
};
