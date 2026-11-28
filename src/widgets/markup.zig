//! Visible text in a BGG article. XML/HTML character references have already
//! been decoded by the gateway. Keep the structural markup that carries meaning
//! in a terminal: paragraphs, quotations, list items, and link destinations.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn plain(a: Allocator, source: []const u8) ![]u8 {
    var text = Text{ .allocator = a };
    defer text.div_quotes.deinit(a);
    errdefer text.bytes.deinit(a);
    var remaining = source;
    while (std.mem.findScalar(u8, remaining, '<')) |start| {
        try text.literal(remaining[0..start]);
        remaining = remaining[start..];
        if (std.mem.startsWith(u8, remaining, "<!--")) {
            const end = std.mem.find(u8, remaining, "-->") orelse break;
            remaining = remaining[end + 3 ..];
        } else if (parseTag(remaining)) |tag| {
            try text.tag(tag);
            remaining = remaining[tag.consumed..];
        } else {
            try text.literal("<");
            remaining = remaining[1..];
        }
    } else try text.literal(remaining);
    return text.bytes.toOwnedSlice(a);
}

const Tag = struct {
    name: []const u8,
    attrs: []const u8,
    closing: bool,
    consumed: usize,

    fn named(self: Tag, name: []const u8) bool {
        return std.ascii.eqlIgnoreCase(self.name, name);
    }
    fn attr(self: Tag, wanted: []const u8) []const u8 {
        var left = self.attrs;
        while (left.len != 0) {
            left = std.mem.trimStart(u8, left, " \t\r\n/");
            const end_name = std.mem.findAny(u8, left, " =\t\r\n") orelse return "";
            const name = left[0..end_name];
            left = std.mem.trimStart(u8, left[end_name..], " \t\r\n");
            if (left.len == 0 or left[0] != '=') continue;
            left = std.mem.trimStart(u8, left[1..], " \t\r\n");
            if (left.len == 0) return "";
            const quote = left[0];
            const quoted = quote == '"' or quote == '\'';
            if (quoted) left = left[1..];
            const end = if (quoted) std.mem.findScalar(u8, left, quote) orelse return "" else std.mem.findAny(u8, left, " \t\r\n") orelse left.len;
            const value = left[0..end];
            if (std.ascii.eqlIgnoreCase(name, wanted)) return value;
            left = left[end + @intFromBool(quoted) ..];
        }
        return "";
    }
};

fn parseTag(src: []const u8) ?Tag {
    const closing = src.len > 1 and src[1] == '/';
    const start: usize = if (closing) 2 else 1;
    if (src.len <= start or !std.ascii.isAlphabetic(src[start])) return null;
    var i = start;
    while (i < src.len and (std.ascii.isAlphanumeric(src[i]) or src[i] == '-')) i += 1;
    const name = src[start..i];
    const attr_start = i;
    var quote: u8 = 0;
    while (i < src.len) : (i += 1) {
        if (quote != 0) {
            if (src[i] == quote) quote = 0;
        } else switch (src[i]) {
            '"', '\'' => quote = src[i],
            '>' => return .{ .name = name, .closing = closing, .attrs = src[attr_start..i], .consumed = i + 1 },
            '<' => return null,
            else => {},
        }
    }
    return null;
}

const Text = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    quotes: usize = 0,
    div_quotes: std.ArrayList(bool) = .empty,
    skip: ?[]const u8 = null,
    link: ?struct { start: usize, url: []const u8 } = null,

    fn separate(self: *Text, amount: u8) !void {
        if (self.bytes.items.len == 0) return;
        const trimmed = std.mem.trimEnd(u8, self.bytes.items, " \t");
        self.bytes.shrinkRetainingCapacity(trimmed.len);
        if (trimmed.len == 0) return;
        const end = std.mem.trimEnd(u8, trimmed, "\n").len;
        if (trimmed.len - end < amount) try self.bytes.appendNTimes(self.allocator, '\n', amount - (trimmed.len - end));
    }

    fn literal(self: *Text, bytes: []const u8) !void {
        if (self.skip != null) return;
        for (bytes) |byte| {
            if ((byte < 32 and byte != '\t' and byte != '\n') or byte == 127) continue;
            if (self.quotes != 0 and byte != '\n' and (self.bytes.items.len == 0 or self.bytes.items[self.bytes.items.len - 1] == '\n')) {
                for (0..self.quotes) |_| try self.bytes.appendSlice(self.allocator, "> ");
            }
            try self.bytes.append(self.allocator, byte);
        }
    }

    fn tag(self: *Text, t: Tag) !void {
        if (self.skip) |skipping| {
            if (t.closing and t.named(skipping)) self.skip = null;
            return;
        }
        if (t.named("script") or t.named("style")) {
            if (!t.closing) self.skip = t.name;
        } else if (t.named("br")) {
            if (!t.closing) try self.bytes.append(self.allocator, '\n');
        } else if (t.named("p")) {
            try self.separate(2);
        } else if (t.named("div") or t.named("blockquote") or t.named("gg-markup-quote")) {
            const quoted = if (!t.named("div")) true else if (t.closing) self.div_quotes.pop() orelse false else mark: {
                const is_quote = std.ascii.eqlIgnoreCase(t.attr("class"), "quote");
                try self.div_quotes.append(self.allocator, is_quote);
                break :mark is_quote;
            };
            try self.separate(if (quoted) 2 else 1);
            if (quoted) {
                if (t.closing) self.quotes -|= 1 else self.quotes += 1;
            }
        } else if (t.named("li") or t.named("ul") or t.named("ol")) {
            try self.separate(1);
            if (t.named("li") and !t.closing) try self.literal("- ");
        } else if (t.named("a")) {
            if (!t.closing) {
                self.link = .{ .start = self.bytes.items.len, .url = t.attr("href") };
            } else if (self.link) |link| {
                self.link = null;
                if (link.url.len == 0) return;
                const caption = self.bytes.items[link.start..];
                const prefix = if (std.mem.endsWith(u8, caption, "...")) caption[0 .. caption.len - 3] else caption;
                if (prefix.len == 0 or std.mem.startsWith(u8, link.url, prefix)) {
                    self.bytes.shrinkRetainingCapacity(link.start);
                    try self.literal(link.url);
                } else {
                    try self.literal(" (");
                    try self.literal(link.url);
                    try self.literal(")");
                }
            }
        }
    }
};

test "article paragraphs, quotes, list items, and full link targets survive formatting" {
    const output = try plain(std.testing.allocator, "<p>First<br>line</p><blockquote>Quote <b>bold</b><br>next</blockquote><div class='quote'>More</div>" ++
        "<ol><li>one</li><li>two</li></ol><p>A <a href='https://example.org/long'>link</a></p>" ++
        "<style>hidden</style>Final 1 < 2");
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualStrings("First\nline\n\n> Quote bold\n> next\n\n> More\n\n- one\n- two\n\nA link (https://example.org/long)\n\nFinal 1 < 2", output);
}
