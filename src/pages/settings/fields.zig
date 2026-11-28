const std = @import("std");
const config = @import("../../config.zig");

/// The settings list order also defines the keyboard traversal order.
pub const Field = enum {
    theme,
    transition,
    selection,
    border,
    density,
    date_format,
    show_images,
    image_protocol,
    list_width,
    thread_width,
    detail_width,
    username,
    token,
    path,

    pub const all = std.enums.values(Field);

    pub fn label(self: Field) []const u8 {
        return switch (self) {
            .theme => "Color Theme",
            .transition => "Transition",
            .selection => "Selection",
            .border => "Border Style",
            .density => "List Density",
            .date_format => "Date Format",
            .show_images => "Show Images",
            .image_protocol => "Image Protocol",
            .list_width => "List Width",
            .thread_width => "Thread Width",
            .detail_width => "Detail Width",
            .username => "Default Username",
            .token => "Token",
            .path => "",
        };
    }

    pub fn textKey(self: Field) config.TextField {
        return switch (self) {
            .show_images, .list_width, .thread_width, .detail_width, .path => unreachable,
            inline else => |f| @field(config.TextField, @tagName(f)),
        };
    }

    pub fn display(self: Field, a: std.mem.Allocator, store: *const config.Store) ![]const u8 {
        return switch (self) {
            .list_width, .thread_width, .detail_width => |f| std.fmt.allocPrint(a, "{d}", .{switch (f) {
                .list_width => store.list_width,
                .thread_width => store.thread_width,
                .detail_width => store.detail_width,
                else => unreachable,
            }}),
            .show_images => if (store.show_images) "ON" else "OFF",
            .username => if (store.username.len == 0) "(not set)" else store.username,
            .path => store.path orelse "(unknown)",
            .token => maskToken(a, store.token),
            inline else => |f| @field(store, @tagName(f)),
        };
    }

    pub fn valueColumn(self: Field) u16 {
        return switch (self) {
            .username => 20,
            .token => 9,
            .path => 2,
            else => 16,
        };
    }

    pub fn section(self: Field) ?[]const u8 {
        return switch (self) {
            .theme => "Interface",
            .show_images => "Display",
            .username => "Collection",
            .token => "API",
            .path => "Config File",
            else => null,
        };
    }

    pub fn bracketed(self: Field) bool {
        return @backingInt(self) <= @backingInt(Field.image_protocol);
    }
};

fn maskToken(a: std.mem.Allocator, token: []const u8) ![]const u8 {
    if (token.len == 0) return "(not set)";
    // A non-ASCII token may have a grapheme spanning the four-byte boundary.
    const expose_ends = token.len > 8 and isAsciiString(token);
    const masked = try a.alloc(u8, token.len);
    @memset(masked, '*');
    if (expose_ends) {
        @memcpy(masked[0..4], token[0..4]);
        @memcpy(masked[token.len - 4 ..], token[token.len - 4 ..]);
    }
    return masked;
}

fn isAsciiString(bytes: []const u8) bool {
    for (bytes) |byte| if (!std.ascii.isAscii(byte)) return false;
    return true;
}
