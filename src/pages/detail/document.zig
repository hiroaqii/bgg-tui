//! Wrapped, styled lines are cached until content or its measuring width changes.
const std = @import("std");
const chasen = @import("chasen");
const display = @import("../../shell/display.zig");
pub const Line = struct {
    label: []const u8 = "",
    text: []const u8 = "",
    col: u16 = 0,
    muted: bool = false,
};

pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    lines: std.ArrayList(Line) = .empty,

    pub fn init(a: std.mem.Allocator) Document {
        return .{ .arena = .init(a) };
    }
    pub fn allocator(self: *Document) std.mem.Allocator {
        return self.arena.allocator();
    }
    pub fn deinit(self: *Document) void {
        self.arena.deinit();
    }
    pub fn add(self: *Document, line: Line) !void {
        try self.lines.append(self.allocator(), line);
    }
    pub fn fmt(self: *Document, comptime pattern: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.allocator(), pattern, args);
    }
    pub fn wrap(self: *Document, value: []const u8, width: u16) !void {
        var paragraphs = std.mem.splitScalar(u8, value, '\n');
        while (paragraphs.next()) |para| {
            var remaining = std.mem.trim(u8, para, " \r\t");
            if (remaining.len == 0) try self.add(.{});
            while (remaining.len > 0) {
                const clipped = chasen.text.clipToWidth(remaining, @max(width, 2));
                var end = clipped.len;
                if (end == 0) return error.InvalidText;
                if (end < remaining.len and remaining[end] != ' ') {
                    if (std.mem.lastIndexOfScalar(u8, clipped, ' ')) |space| end = space;
                }
                try self.add(.{ .text = remaining[0..end] });
                remaining = std.mem.trimStart(u8, remaining[end..], " ");
            }
        }
    }
    pub fn draw(self: *const Document, surface: *chasen.Surface, top: u16, height: u16, position: usize, palette: display.Palette) !void {
        const max = self.lines.items.len -| height;
        const offset = @min(max, position);
        for (self.lines.items[offset..][0..@min(height, self.lines.items.len - offset)], 0..) |row, i| {
            const y = top +| @as(u16, @intCast(i));
            _ = surface.borrowTextAt(0, y, row.label, palette.title);
            _ = surface.borrowTextAt(row.col, y, row.text, if (row.muted) palette.subtle else .{});
        }
        if (max > 0) _ = try surface.printAt(0, top +| height, palette.subtle, "({d}/{d})", .{ offset + 1, max + 1 });
    }
};

/// XML text and embedded entities are decoded by the gateway. Keep paragraph breaks from HTML.
pub fn plain(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '<') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '>')) |end| {
                const tag = std.mem.trim(u8, text[i + 1 .. end], " /");
                if (std.ascii.eqlIgnoreCase(tag, "br") or std.ascii.eqlIgnoreCase(tag, "p"))
                    try out.writer.writeByte('\n');
                i = end + 1;
                continue;
            }
        }
        if (c >= 32 or c == '\n' or c == '\t') try out.writer.writeByte(c);
        i += 1;
    }
    return out.toOwnedSlice();
}

test "paragraphs preserve blank lines and wrap wide characters" {
    var document = Document.init(std.testing.allocator);
    defer document.deinit();
    const text = try plain(document.allocator(), "海辺\n<br>古城 & Co.");
    try document.wrap(text, 4);
    try std.testing.expectEqualStrings("海辺", document.lines.items[0].text);
    try std.testing.expectEqualStrings("", document.lines.items[1].text);
    try std.testing.expectEqualStrings("古城", document.lines.items[2].text);
    try std.testing.expectEqualStrings("&", document.lines.items[3].text);
}
