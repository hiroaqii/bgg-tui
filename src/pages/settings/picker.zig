const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;
const config = @import("../../config.zig");
const display = @import("../../shell/display.zig");
const motion = @import("../../shell/motion.zig");
const Field = @import("fields.zig").Field;

pub const Picker = struct {
    field: Field,
    selected: usize,
    committed: usize,
    started: u64,

    pub fn init(field: Field, current: []const u8, frame: u64) Picker {
        const index = choiceIndex(config.choices(field.textKey()), current);
        return .{ .field = field, .selected = index, .committed = index, .started = frame };
    }

    pub fn value(self: Picker) []const u8 {
        return config.choices(self.field.textKey())[self.selected];
    }

    pub fn move(self: *Picker, key: chasen.Key, frame: u64) void {
        const count = config.choices(self.field.textKey()).len;
        const split = (count + 1) / 2;
        const next = if (key.matches('j', .{}) or key.matches(chasen.Key.down, .{}))
            @min(self.selected + 1, count - 1)
        else if (key.matches('k', .{}) or key.matches(chasen.Key.up, .{}))
            self.selected -| 1
        else if (self.field == .transition and self.selected < split and (key.matches('l', .{}) or key.matches(chasen.Key.right, .{})))
            @min(self.selected + split, count - 1)
        else if (self.field == .transition and self.selected >= split and (key.matches('h', .{}) or key.matches(chasen.Key.left, .{})))
            self.selected - split
        else
            self.selected;
        if (self.selected != next) {
            self.selected = next;
            self.started = frame;
        }
    }

    pub fn view(self: Picker, area: *chasen.Surface, p: display.Palette, frame: u64) void {
        const size = area.size();
        if (size.width < 34 or size.height < 12) return;
        const options = config.choices(self.field.textKey());
        const grid = self.field == .transition;
        const first_row: u16 = if (grid) 10 else 0;
        const rows = if (grid) (options.len + 1) / 2 else options.len;
        const panel = ui.Overlay.frame(area, .{
            .size = .{ .width = if (grid) 56 else 30, .height = @min(size.height - 2, first_row + @as(u16, @intCast(rows)) + 4) },
            .panel = .{ .title = self.field.label(), .title_style = p.title, .border_style = p.border, .border = display.borderFor(self.value()) },
        }) orelse return;
        panel.view();
        var content = panel.contentSurface();
        if (grid) self.preview(&content, p, frame);
        const visible_rows = content.size().height -| first_row;
        const skipped = @min(self.selected % rows, rows -| visible_rows);
        for (options, 0..) |item, i| {
            const y = i % rows;
            if (y < skipped or y >= skipped + visible_rows) continue;
            const row = first_row + @as(u16, @intCast(y - skipped));
            const col: u16 = if (i < rows) 0 else @max(20, content.size().width / 2);
            _ = content.borrowTextAt(
                .{ .col = col, .row = row },
                if (i == self.selected) "> " else "  ",
                .{ .bold = i == self.selected },
            );
            _ = content.borrowTextAt(
                .{ .col = col + 2, .row = row },
                if (i == self.committed) "*" else " ",
                if (i == self.committed) .{ .fg = p.accent } else p.muted,
            );
            if (i == self.selected) {
                motion.focus(&content, col + 4, row, item, p.focus, if (self.field == .selection) self.value() else "none", frame);
            } else _ = content.borrowTextAt(.{ .col = col + 4, .row = row }, item, .{});
        }
    }

    fn preview(self: Picker, content: *chasen.Surface, p: display.Palette, frame: u64) void {
        if (content.size().height < 9) return;
        var area = content.child(.{ .col = 0, .row = 0, .width = content.size().width, .height = 9 });
        const lines = [_][]const u8{
            "Transition preview",            "BoardGameGeek",              "Hot Games -> Detail",
            "  #   title              rank", "  1   CATAN              1", "  2   Ark Nova           2",
            "  3   Brass Birmingham   3",    "  4   Dune Imperium      4", "  5   Wingspan           5",
        };
        for (lines, 0..) |line, row| {
            const style = switch (row) {
                0, 3 => p.muted,
                1 => p.title,
                else => p.subtle,
            };
            _ = area.borrowTextAt(.{ .col = 1, .row = @intCast(row) }, line, style);
        }
        var animation: motion.State = .{};
        animation.start(self.value(), self.started);
        animation.loopFrame(frame -| self.started);
        animation.draw(&area);
    }
};

pub fn choiceIndex(options: []const []const u8, current: []const u8) usize {
    for (options, 0..) |choice, i| if (std.mem.eql(u8, choice, current)) return i;
    return 0;
}
