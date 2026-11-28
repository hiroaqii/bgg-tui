//! A preview belongs to the displayed page. The same page supplies both its
//! logical selection and the rectangle where the terminal may paint it.
const chasen = @import("chasen");
const covers = @import("../covers/root.zig");
const Store = @import("../config.zig").Store;
const Library = @import("library.zig").Library;
const Hot = @import("../pages/hot.zig").State;
const Collection = @import("../pages/collection.zig").State;
const Detail = @import("../pages/detail.zig").State;
const Palette = @import("display.zig").Palette;

pub const Source = union(enum) {
    none,
    hot: *const Hot,
    collection: *const Collection,
    detail: *const Detail,

    pub fn catalog(l: *const Library) Source {
        return switch (l.kind) {
            .hot => .{ .hot = &l.hot },
            .collection => .{ .collection = &l.collection },
            .search => .none,
        };
    }
    pub fn candidate(self: Source, terminal: chasen.Size, store: *const Store) ?covers.Candidate {
        return switch (self) {
            .none => null,
            .detail => |page| blk: {
                if (!page.coverVisible(store)) return null;
                const game = page.game().?;
                break :blk .{ .source = .detail, .game_id = game.id, .url = if (game.thumbnail.len > 0) game.thumbnail else game.image };
            },
            inline .collection, .hot => |page, tag| blk: {
                if (!page.coverVisible(terminal, store)) return null;
                const game = page.coverCandidate().?;
                break :blk .{ .source = if (tag == .hot) .hot else .collection, .game_id = game.id, .url = game.thumbnail };
            },
        };
    }
    pub fn view(self: Source, controller: anytype, body: *chasen.Surface, p: Palette, border: []const u8, store: *const Store) !void {
        var area = switch (self) {
            .none => return,
            inline else => |page| page.coverSurface(body, store) orelse return,
        };
        try controller.view(&area, p, border, if (self == .detail) "Cover" else "Preview");
    }
};
