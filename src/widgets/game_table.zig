const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");
const bgg = @import("../bgg/root.zig");
const config = @import("../config.zig");
const Selection = @import("catalog_view.zig").Selection;
const catalog = @import("catalog.zig");
const display = @import("../shell/display.zig");

const Column = ui.ColumnList.Column;
const Cell = ui.ColumnList.Cell;
const stat_columns = [_]Column{
    .{ .width = .{ .fixed = 1 }, .alignment = .right },
    .{ .width = .{ .fixed = 5 } },
    .{ .width = .{ .fixed = 1 }, .alignment = .right },
    .{ .width = .{ .fixed = 5 } },
    .{ .width = .{ .fixed = 6 }, .alignment = .right },
};
const hot_columns = [_]Column{ .{ .width = .{ .fixed = 4 } }, .{ .width = .flex } } ++ stat_columns;
const collection_columns = [_]Column{.{ .width = .flex }} ++ stat_columns ++ [_]Column{.{ .width = .{ .fixed = 8 }, .alignment = .right }};

pub const Stats = std.AutoHashMapUnmanaged(u32, bgg.Game);
pub const Source = union(enum) { hot: *const Stats, collection };

fn rating(a: std.mem.Allocator, value: f64) ![]const u8 {
    return if (value > 0) std.fmt.allocPrint(a, "{d:.2}", .{value}) else "-";
}

fn statCells(a: std.mem.Allocator, first_symbol: []const u8, first: f64, second_symbol: []const u8, second: f64, rank: u32, accent: chasen.Color) ![5]Cell {
    return .{
        .{ .text = first_symbol, .style = .{ .fg = accent } },
        .{ .text = try rating(a, first) },
        .{ .text = second_symbol, .style = .{ .fg = accent } },
        .{ .text = try rating(a, second) },
        .{ .text = if (rank == 0) "-" else try std.fmt.allocPrint(a, "#{d}", .{rank}) },
    };
}

fn cellsFor(a: std.mem.Allocator, game: bgg.Game, source: Source, accent: chasen.Color) !*[7]Cell {
    const cells = try a.create([7]Cell);
    cells.* = @splat(.{ .text = "" });
    const name = try catalog.gameLabel(a, game);
    switch (source) {
        .hot => |stats| {
            cells[0] = .{ .text = try std.fmt.allocPrint(a, "#{d}", .{game.hot_rank}) };
            cells[1] = .{ .text = name };
            if (stats.get(game.id)) |g| cells[2..7].* = try statCells(a, "★", g.rating, "⚖", g.weight, g.rank, accent);
        },
        .collection => {
            cells[0] = .{ .text = name };
            cells[1..6].* = try statCells(a, "♥", game.user_rating, "★", game.rating, game.rank, accent);
            if (game.plays != 0) cells[6] = .{ .text = try std.fmt.allocPrint(a, "plays {d}", .{game.plays}) };
        },
    }
    return cells;
}

/// Format only visible rows. The terminal frame owns all cell slices.
pub fn draw(area: *chasen.Surface, list: *const catalog.List, source: Source, p: display.Palette, selection: Selection) !void {
    const range = ui.ListViewport.visibleRange(list.visible.items.len, list.focus.focused(), area.size().height);
    if (range.start == range.end) return;
    const a = area.frameAllocator();
    const rows = try a.alloc(ui.ColumnList.Row, range.end - range.start);
    for (rows, list.visible.items[range.start..range.end]) |*row, index| row.* = try cellsFor(a, list.games[index], source, p.accent);
    var table = ui.ColumnList.init(.{ .columns = if (source == .hot) &hot_columns else &collection_columns, .rows = rows });
    table.focus.index = list.focus.focused() - range.start;
    table.view(area, .{ .focused_style = p.focus, .column_gap = 1, .show_cursor = false, .focused_text_drawer = Selection.columnDrawer, .focused_text_drawer_context = &selection });
}

pub fn listSize(terminal: chasen.Size, store: *const config.Store) chasen.Size {
    const body = ui.Panel.contentRectFor(.{ .col = 0, .row = 0, .width = terminal.width, .height = terminal.height -| 1 }, .all(1));
    return .{ .width = @min(body.width, @max(store.list_width, 96)), .height = @min(body.height, 34) };
}

pub fn previewRect(size: chasen.Size, store: *const config.Store, top: u16, bottom_reserved: u16) ?chasen.Rect {
    const bottom = size.height -| bottom_reserved;
    if (!store.show_images or std.mem.eql(u8, store.image_protocol, "off") or size.width < 94 or bottom <= top + 5) return null;
    return .{ .col = size.width - 20, .row = top, .width = 20, .height = @min(10, bottom - top - 1) };
}
