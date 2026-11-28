//! BGG descriptions and posts may contain HTML references inside already-decoded XML text.
const std = @import("std");

pub fn decode(a: std.mem.Allocator, input: []const u8) ![]const u8 {
    var output: std.ArrayList(u8) = .empty;
    var cursor: usize = 0;
    while (std.mem.findScalarPos(u8, input, cursor, '&')) |at| {
        try output.appendSlice(a, input[cursor..at]);
        cursor = at + 1;
        const limit = @min(input.len, cursor + 32);
        const end = std.mem.findScalarPos(u8, input[0..limit], cursor, ';');
        if (end) |stop| {
            if (unescape(input[cursor..stop])) |cp| {
                var bytes: [4]u8 = undefined;
                const count = try std.unicode.utf8Encode(cp, &bytes);
                try output.appendSlice(a, bytes[0..count]);
                cursor = stop + 1;
                continue;
            }
        }
        try output.append(a, '&');
    }
    try output.appendSlice(a, input[cursor..]);
    return output.items;
}

fn unescape(code: []const u8) ?u21 {
    const named = std.StaticStringMap(u21).initComptime(.{
        .{ "amp", '&' },  .{ "apos", '\'' }, .{ "quot", '"' }, .{ "lt", '<' }, .{ "gt", '>' },
        .{ "nbsp", ' ' },
        .{ "ndash", '–' },
        .{ "mdash", '—' },
        .{ "hellip", '…' },
        .{ "lsquo", '‘' },
        .{ "rsquo", '’' },
        .{ "ldquo", '“' },
        .{ "rdquo", '”' },
        .{ "copy", '©' },
        .{ "reg", '®' },
        .{ "trade", '™' },
        .{ "times", '×' },
    });
    if (code.len < 2 or code[0] != '#') return named.get(code);
    const hex = code[1] == 'x' or code[1] == 'X';
    const cp = std.fmt.parseInt(u21, code[if (hex) @as(usize, 2) else 1..], if (hex) 16 else 10) catch return null;
    if (cp < 32 and cp != '\t' and cp != '\n' and cp != '\r') return null;
    if (cp >= 0x7f and cp <= 0x9f) return null;
    return if (std.unicode.utf8ValidCodepoint(cp)) cp else null;
}
