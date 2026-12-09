const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const display = @import("../shell/display.zig");
const motion = @import("../shell/motion.zig");
const catalog = @import("catalog.zig");

pub const hint = ui.key_hint.item;
pub const move = hint("↑/↓/j/k", "move");
pub const detail = hint("Enter", "detail");
pub const filter = hint("/", "filter");
pub const sort = hint("s", "sort");
pub const menu = hint("m", "menu");
pub const filter_hints = [_]ui.key_hint.Item{ hint("Type", "filter"), hint("↑/↓", "move"), detail, hint("Esc", "clear") };

pub fn listArea(body: *chasen.Surface, width: u16) chasen.Surface {
    return display.center(body, @max(width, 96), 34);
}

pub fn footer(area: *chasen.Surface, p: display.Palette, hints: []const ui.key_hint.Item, lines: u16) !void {
    _ = try ui.key_hint.draw(area, 0, area.size().height -| lines, hints, .{
        .style = p.subtle,
        .max_lines = lines,
        .overflow = if (lines > 1) .wrap else .ellipsis,
    });
}

pub fn textField(area: *chasen.Surface, input: *const ui.TextInput, row: u16, prefix: []const u8, style: chasen.TextStyle) void {
    const col = chasen.text.displayWidth(prefix);
    _ = area.borrowTextAt(.{ .col = 0, .row = row }, prefix, style);
    var field = area.child(.{ .col = col, .row = row, .width = area.size().width -| col, .height = 1 });
    input.view(&field, .{});
}

pub const Guidance = struct { heading: []const u8, description: []const u8 };

pub fn prompt(body: *chasen.Surface, p: display.Palette, input: *const ui.TextInput, title: []const u8, prefix: []const u8, guidance: Guidance, submit: []const u8) !void {
    var area = display.center(body, 56, 9);
    _ = area.borrowTextAt(.{ .col = 0, .row = 0 }, title, p.title);
    var field_area = area.child(.{ .col = 0, .row = 2, .width = if (prefix.len == 0) @min(area.size().width, 48) else area.size().width, .height = 1 });
    textField(&field_area, input, 0, prefix, p.subtle);
    var heading_style = p.muted;
    heading_style.bold = true;
    _ = area.borrowTextAt(.{ .col = 0, .row = 4 }, guidance.heading, heading_style);
    _ = area.borrowTextAt(.{ .col = 0, .row = 5 }, guidance.description, p.muted);
    try footer(&area, p, &.{ hint("Enter", submit), hint("Esc", "menu") }, 1);
}

pub fn message(area: *chasen.Surface, heading: []const u8, description: []const u8, editing: bool) void {
    const block = ui.MessageBlock.init(.{ .title = heading, .message = description });
    block.view(area, .{ .hide_cursor = !editing });
}

pub fn loading(area: *chasen.Surface, heading: []const u8, description: []const u8, p: display.Palette, frame: u64) void {
    const block = ui.MessageBlock.init(.{ .title = heading, .message = description });
    block.view(area, .{});
    if (block.layout(area.size()).message) |point| {
        motion.focus(area, point.col, point.row, description, p.muted, "scan", frame);
    }
}

pub const Selection = struct {
    name: []const u8,
    frame: u64,

    pub fn draw(self: Selection, area: *chasen.Surface, x: u16, y: u16, text: []const u8, style: chasen.TextStyle) void {
        motion.focus(area, x, y, text, style, self.name, self.frame);
    }

    pub fn columnDrawer(area: *chasen.Surface, x: u16, y: u16, text: []const u8, style: chasen.TextStyle, context: ?*const anyopaque) void {
        const self: *const Selection = @ptrCast(@alignCast(context.?));
        self.draw(area, x, y, text, style);
    }
};

pub fn rows(area: *chasen.Surface, top: u16, bottom: u16, width: u16) chasen.Surface {
    return area.child(.{ .col = 0, .row = top, .width = width, .height = area.size().height -| top -| bottom });
}

pub fn position(area: *chasen.Surface, list: *const catalog.List, legend: []const u8, p: display.Palette) !void {
    _ = try area.printAt(
        .{ .col = 0, .row = 2 },
        p.subtle,
        "{d}/{d}{s}",
        .{ list.focus.focused() + 1, list.visible.items.len, legend },
    );
}

pub fn names(area: *chasen.Surface, list: *const catalog.List, p: display.Palette, selection: Selection) !void {
    const range = ui.ListViewport.visibleRange(list.visible.items.len, list.focus.focused(), area.size().height);
    const a = area.frameAllocator();
    const labels = try a.alloc([]const u8, range.end - range.start);
    for (labels, list.visible.items[range.start..range.end]) |*label, index| {
        label.* = list.labels[index];
    }
    var view = ui.List.init(.{ .items = labels });
    view.focus.index = list.focus.focused() -| range.start;
    ui.ListViewport.view(&view, area, .{ .focused_style = p.focus, .show_cursor = false });
    if (labels.len != 0) selection.draw(area, 2, @intCast(view.focus.index), labels[view.focus.index], p.focus);
}
