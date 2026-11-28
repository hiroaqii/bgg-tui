//! A projection is a list of source indices. A row always opens the same
//! game that was drawn, including after sorting or filtering by status.
const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");
const bgg = @import("../bgg/root.zig");
const jobs = @import("../jobs.zig");

pub const Action = union(enum) {
    none,
    menu,
    quit,
    detail: u32,
    /// Query slices are borrowed for the current dispatch.
    request: struct { generation: u64, query: bgg.Query },
};

pub const Pending = struct {
    generation: u64 = 0,
    kind: ?std.meta.Tag(bgg.Query) = null,

    pub fn start(self: *Pending, query: bgg.Query) Action {
        self.generation += 1;
        self.kind = query;
        return .{ .request = .{ .generation = self.generation, .query = query } };
    }

    pub fn finish(self: *Pending, reply: jobs.Reply) bool {
        if (self.generation != reply.generation or self.kind != reply.kind) return false;
        self.kind = null;
        return true;
    }
};

pub fn key(e: chasen.Event, cp: u21) bool {
    return e == .key_press and e.key_press.matches(cp, .{});
}

/// Copies printable pasted scalars to the input in this dispatch.
pub fn edit(input: *ui.TextInput, e: chasen.Event) !void {
    if (e == .paste) {
        const view = std.unicode.Utf8View.init(e.paste) catch return;
        var iter = view.iterator();
        while (iter.nextCodepoint()) |cp| {
            if (cp < ' ' or (cp >= 0x7f and cp <= 0x9f)) continue;
            try input.update(.{ .insert = cp });
        }
    } else if (input.handleEvent(e)) |msg| try input.update(msg);
}

pub const List = struct {
    allocator: std.mem.Allocator,
    owner: ?jobs.Reply = null,
    games: []const bgg.Game = &.{},
    visible: std.ArrayList(usize) = .empty,
    focus: ui.FocusList = .{},
    filter: ui.TextInput,
    filtering: bool = false,
    alphabetical: bool = false,
    status_mask: u8 = 0,
    status_count: usize = 0,

    pub fn init(a: std.mem.Allocator, placeholder: []const u8) !List {
        return .{ .allocator = a, .filter = try ui.TextInput.init(a, .{ .placeholder = placeholder }) };
    }

    pub fn deinit(self: *List) void {
        self.reset();
        self.visible.deinit(self.allocator);
        self.filter.deinit();
    }

    pub fn reset(self: *List) void {
        self.visible.clearRetainingCapacity();
        self.focus = .{};
        self.games = &.{};
        self.status_count = 0;
        if (self.owner) |*owner| owner.deinit();
        self.owner = null;
        self.alphabetical = false;
        self.filtering = false;
        self.filter.update(.clear) catch unreachable;
    }

    /// Takes ownership after capacity is available. On allocation failure
    /// the caller still owns reply and the previous list remains usable.
    pub fn install(self: *List, reply: jobs.Reply, games: []const bgg.Game) !void {
        try self.visible.ensureTotalCapacity(self.allocator, games.len);
        self.reset();
        self.owner = reply;
        self.games = games;
        self.rebuild();
    }

    pub fn rebuild(self: *List) void {
        self.visible.clearRetainingCapacity();
        self.status_count = 0;
        const needle = self.filter.text();
        for (self.games, 0..) |game, source| {
            if (self.status_mask != 0 and self.status_mask & game.status == 0) continue;
            self.status_count += 1;
            if (self.filtering and std.ascii.findIgnoreCase(game.name, needle) == null) continue;
            self.visible.appendAssumeCapacity(source);
        }
        if (self.alphabetical) std.mem.sort(usize, self.visible.items, self.games, lessName);
        self.focus = ui.FocusList.init(self.visible.items.len);
    }

    fn lessName(games: []const bgg.Game, left: usize, right: usize) bool {
        return switch (std.ascii.orderIgnoreCase(games[left].name, games[right].name)) {
            .eq => left < right,
            .lt => true,
            .gt => false,
        };
    }

    pub fn current(self: *const List) ?bgg.Game {
        if (self.visible.items.len == 0) return null;
        return self.games[self.visible.items[self.focus.focused()]];
    }

    pub fn toggleSort(self: *List) void {
        self.alphabetical = !self.alphabetical;
        self.rebuild();
    }

    /// Handles list-local keys. null delegates a key to the page. During
    /// filtering all printable keys are input, including q, m and ?.
    pub fn event(self: *List, e: chasen.Event) !?Action {
        if (key(e, chasen.Key.up) or (!self.filtering and key(e, 'k'))) {
            self.focus.movePrev();
        } else if (key(e, chasen.Key.down) or (!self.filtering and key(e, 'j'))) {
            self.focus.moveNext();
        } else if (key(e, chasen.Key.enter)) {
            if (self.current()) |game| return .{ .detail = game.id };
        } else if (self.filtering) {
            if (key(e, chasen.Key.escape)) {
                self.filtering = false;
                try self.filter.update(.clear);
            } else {
                try edit(&self.filter, e);
            }
            self.rebuild();
        } else if (key(e, '/')) {
            self.filtering = true;
            self.rebuild();
        } else return null;
        return .none;
    }
};

pub fn gameLabel(a: std.mem.Allocator, game: bgg.Game) ![]const u8 {
    if (game.year.len == 0) return game.name;
    return std.fmt.allocPrint(a, "{s} ({s})", .{ game.name, game.year });
}

pub fn release(reply: jobs.Reply) void {
    var owned = reply;
    owned.deinit();
}

test "selection uses projected source IDs through sorting, status and filter" {
    var list = try List.init(std.testing.allocator, "Filter");
    defer list.deinit();
    const games = [_]bgg.Game{ .{ .id = 8, .name = "Zoo", .status = 1 }, .{ .id = 42, .name = "Alpha", .status = 3 }, .{ .id = 19, .name = "Alpine", .status = 2 } };
    list.games = &games;
    try list.visible.ensureTotalCapacity(list.allocator, games.len);
    list.status_mask = 1;
    list.toggleSort();
    _ = try list.event(.{ .key_press = .{ .codepoint = '/' } });
    _ = try list.event(.{ .paste = "AL" });
    try std.testing.expectEqual(@as(usize, 1), list.visible.items.len);
    try std.testing.expectEqual(@as(u32, 42), (try list.event(.{ .key_press = .{ .codepoint = chasen.Key.enter } })).?.detail);
}
