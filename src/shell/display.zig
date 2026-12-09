const std = @import("std");
const chasen = @import("chasen");
const ui = chasen.ui;

pub const Palette = struct {
    accent: chasen.Color,
    title: chasen.TextStyle,
    focus: chasen.TextStyle,
    muted: chasen.TextStyle = .{ .fg = .gray },
    subtle: chasen.TextStyle = .{ .dim = true },
    border: chasen.TextStyle,

    pub fn init(name: []const u8) Palette {
        const colors = std.StaticStringMap(chasen.Color).initComptime([_]struct { []const u8, chasen.Color }{
            .{ "blue", .{ .index = 12 } },
            .{ "red", .{ .rgb = .{ 243, 139, 168 } } },
            .{ "purple", .{ .rgb = .{ 203, 166, 247 } } },
            .{ "pink", .{ .rgb = .{ 245, 194, 231 } } },
            .{ "yellow", .{ .rgb = .{ 249, 226, 175 } } },
            .{ "orange", .{ .rgb = .{ 250, 179, 135 } } },
            .{ "matcha", .{ .rgb = .{ 118, 150, 86 } } },
            .{ "mono", .default },
        });
        const accent = colors.get(name) orelse chasen.Color{ .index = 14 };
        return .{
            .accent = accent,
            .title = .{ .fg = accent, .bold = true },
            .focus = .{ .fg = accent, .bold = true, .reverse = accent == .default },
            .border = .{ .fg = accent, .dim = true },
        };
    }
};

pub fn borderFor(name: []const u8) ui.Panel.Border {
    return ui.Panel.Border.preset(std.meta.stringToEnum(ui.Panel.Border.Preset, name) orelse .rounded);
}

/// Draw the shared outer panel, reserving the final terminal row for status.
pub fn frame(surface: *chasen.Surface, palette: Palette, border: []const u8, title: []const u8) chasen.Surface {
    surface.hideCursor();
    const size = surface.size();
    var panel_area = surface.child(.{ .col = 0, .row = 0, .width = size.width, .height = size.height -| 1 });
    const panel = ui.Panel.frame(&panel_area, .{
        .title = title,
        .title_style = palette.title,
        .border_style = palette.border,
        .border = borderFor(border),
    });
    panel.view();
    return panel.contentSurface();
}

pub fn status(surface: *chasen.Surface, version: []const u8, title: []const u8, right: []const u8) !void {
    const size = surface.size();
    if (size.height == 0) return;
    var area = surface.child(.{ .col = 0, .row = size.height - 1, .width = size.width, .height = 1 });
    const version_label = try std.fmt.allocPrint(surface.frameAllocator(), "bgg-tui {s}", .{version});
    const line = ui.StatusLine.init(.{ .left = version_label, .center = title, .right = right });
    line.view(&area, .{});
}

pub fn center(surface: *chasen.Surface, width: u16, height: u16) chasen.Surface {
    const size = surface.size();
    return surface.child(ui.layout.center(
        .{ .col = 0, .row = 0, .width = size.width, .height = size.height },
        .{ .width = width, .height = height },
    ));
}

pub fn hints(surface: *chasen.Surface, row: u16, items: []const ui.key_hint.Item, palette: Palette, centered: bool, max_lines: u16) !void {
    var key_style = palette.subtle;
    key_style.bold = true;
    const opts: ui.key_hint.DrawOptions = .{
        .style = palette.subtle,
        .key_style = key_style,
        .overflow = if (max_lines > 1) .wrap else .ellipsis,
        .max_lines = max_lines,
    };
    const x = if (centered) (surface.size().width -| ui.key_hint.width(items, opts)) / 2 else 0;
    _ = try ui.key_hint.draw(surface, x, row, items, opts);
}

test "shell keeps status outside a rounded content panel" {
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(60, 12);
    defer terminal.deinit();

    const p = Palette.init("mono");
    try std.testing.expect(p.focus.reverse);
    var body = frame(&terminal.surface, p, "rounded", "BoardGameGeek");
    _ = body.borrowTextAt(.{ .col = 0, .row = 0 }, "Body", .{});
    try status(&terminal.surface, "dev", "Main Menu", "?: help");
    try terminal.expectCellText(.{ .col = 0, .row = 0 }, "╭");
    try terminal.expectCellText(.{ .col = 2, .row = 2 }, "B");
    try terminal.expectCellText(.{ .col = 0, .row = 10 }, "╰");
    try terminal.expectCellText(.{ .col = 0, .row = 11 }, "b");
}
