const std = @import("std");
const chasen = @import("chasen");
const bgg = @import("../bgg/root.zig");
const config = @import("../config.zig");
const jobs = @import("../jobs.zig");
const catalog = @import("../widgets/catalog.zig");
const layout = @import("../widgets/catalog_view.zig");
const table = @import("../widgets/game_table.zig");
const display = @import("../shell/display.zig");

pub const State = struct {
    list: catalog.List,
    pending: catalog.Pending = .{},
    stats: table.Stats = .empty,
    stats_owner: ?jobs.Reply = null,
    failure: ?anyerror = null,

    pub fn init(a: std.mem.Allocator) !State {
        return .{ .list = try catalog.List.init(a, "Filter hot games") };
    }

    pub fn deinit(self: *State) void {
        self.stats.deinit(self.list.allocator);
        if (self.stats_owner) |*owner| owner.deinit();
        self.list.deinit();
    }

    pub fn enter(self: *State, _: *const config.Store) !catalog.Action {
        if (self.list.owner != null or self.pending.kind != null) return .none;
        self.failure = null;
        return self.pending.start(.hot);
    }

    /// Hot is shared across visits. A worker may populate it while hidden.
    pub fn leave(_: *State) void {}

    pub fn title(_: *const State) []const u8 {
        return "hot games";
    }

    pub fn allowsHelp(self: *const State) bool {
        return !self.list.filtering;
    }

    pub fn event(self: *State, e: chasen.Event) !catalog.Action {
        if (self.list.owner != null) {
            if (try self.list.event(e)) |action| return action;
            if (catalog.key(e, 's')) self.list.toggleSort();
        }
        if (catalog.key(e, 'm')) return .menu;
        if (catalog.key(e, 'q') or catalog.key(e, chasen.Key.escape)) return .quit;
        return .none;
    }

    pub fn accept(self: *State, reply: jobs.Reply) !catalog.Action {
        if (!self.pending.finish(reply)) {
            catalog.release(reply);
            return .none;
        }
        if (reply.failure) |err| {
            if (reply.kind == .hot) self.failure = err;
            catalog.release(reply);
            return .none;
        }
        switch (reply.kind) {
            .hot => {
                const games = reply.data.?.hot;
                var owned = reply;
                // Allocate IDs in the reply's arena before moving the arena into
                // the list. They outlive the synchronous handoff to the worker.
                const ids = owned.arena.allocator().alloc(u32, games.len) catch |err| {
                    owned.deinit();
                    return err;
                };
                for (games, ids) |game, *id| id.* = game.id;
                try self.list.install(owned, games);
                return if (ids.len != 0) self.pending.start(.{ .stats = ids }) else .none;
            },
            .stats => {
                errdefer catalog.release(reply);
                const games = reply.data.?.stats;
                try self.stats.ensureTotalCapacity(self.list.allocator, @intCast(games.len));
                self.stats.clearRetainingCapacity();
                for (games) |game| self.stats.putAssumeCapacity(game.id, game);
                if (self.stats_owner) |*old| old.deinit();
                self.stats_owner = reply;
            },
            else => catalog.release(reply),
        }
        return .none;
    }

    pub fn coverCandidate(self: *const State) ?bgg.Game {
        return self.list.current();
    }

    const preview_top = 4;

    fn listTop(self: *const State) u16 {
        return if (self.list.filtering) 6 else 4;
    }

    pub fn coverVisible(self: *const State, size: chasen.Size, store: *const config.Store) bool {
        return self.coverCandidate() != null and table.previewRect(table.listSize(size, store), store, preview_top, 1) != null;
    }

    pub fn coverSurface(self: *const State, body: *chasen.Surface, store: *const config.Store) ?chasen.Surface {
        if (self.coverCandidate() == null) return null;
        var area = layout.listArea(body, store.list_width);
        return area.child(table.previewRect(area.size(), store, preview_top, 1) orelse return null);
    }

    pub fn view(self: *const State, body: *chasen.Surface, p: display.Palette, store: *const config.Store, frame: u64) !void {
        var area = layout.listArea(body, store.list_width);
        _ = try area.printAt(
            .{ .col = 0, .row = 0 },
            p.title,
            "Hot Games ({s})",
            .{if (self.list.alphabetical) "name" else "rank"},
        );
        if (self.list.filtering and self.list.games.len != 0) layout.textField(&area, &self.list.filter, 4, "Filter: ", p.subtle);
        if (self.failure) |err| {
            layout.message(&area, "Could not load hot games.", @errorName(err), false);
        } else if (self.list.owner == null) {
            layout.loading(&area, "Hot Games", "Loading BoardGameGeek hot games...", p, frame);
        } else if (self.list.games.len == 0) {
            layout.message(&area, "No hot games", "BGG did not return any hot games.", false);
        } else if (self.list.current() == null) {
            layout.message(&area, "No matches", "No hot games match the filter.", true);
        } else {
            try layout.position(&area, &self.list, " trending games  ★ Rating  ⚖ Weight  #Rank", p);
            const top = self.listTop();
            const panel = table.previewRect(area.size(), store, preview_top, 1);
            var rows = layout.rows(&area, top, 2, if (panel) |rect| rect.col - 2 else area.size().width);
            try table.draw(&rows, &self.list, .{ .hot = &self.stats }, p, .{ .name = store.selection, .frame = frame });
        }
        try layout.footer(&area, p, if (self.list.filtering) &layout.filter_hints else &.{
            layout.move, layout.detail, layout.filter, layout.sort, layout.menu, layout.hint("Esc/q", "quit"),
        }, 1);
    }
};

test "returning to Hot shares the outstanding request and optional stats cannot erase its games" {
    const a = std.testing.allocator;
    var state = try State.init(a);
    defer state.deinit();
    var store = config.Store.defaults(a);
    const request = (try state.enter(&store)).request;
    state.leave();
    try std.testing.expect(try state.enter(&store) == .none);
    const next = (try state.accept(.{
        .generation = request.generation,
        .kind = .hot,
        .arena = .init(a),
        .data = .{ .hot = &.{.{ .id = 11, .name = "Example", .thumbnail = "fixture" }} },
    })).request;
    try std.testing.expectEqualSlices(u32, &.{11}, next.query.stats);
    _ = try state.accept(jobs.Reply.failed(a, .stats, next.generation, error.Timeout));
    try std.testing.expectEqualStrings("fixture", state.coverCandidate().?.thumbnail);
    state.leave();
    try std.testing.expect(try state.enter(&store) == .none);
}
