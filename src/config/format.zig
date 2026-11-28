//! Encoding for the scalar, table, and string-array forms used by config.toml.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

pub fn withoutComment(line: []const u8) []const u8 {
    var quote: u8 = 0;
    var escaped = false;
    for (line, 0..) |c, i| {
        if (escaped) {
            escaped = false;
        } else if (quote == '"' and c == '\\') {
            escaped = true;
        } else if (quote != 0) {
            if (c == quote) quote = 0;
        } else if (c == '"' or c == '\'') {
            quote = c;
        } else if (c == '#') {
            return trim(line[0..i]);
        }
    }
    return trim(line);
}

pub const Pair = struct {
    key: []const u8,
    value: []const u8,

    pub fn parse(line: []const u8) error{InvalidConfig}!Pair {
        const sep = std.mem.findScalar(u8, line, '=') orelse return error.InvalidConfig;
        const key = trim(line[0..sep]);
        const value = trim(line[sep + 1 ..]);
        if (key.len == 0 or value.len == 0) return error.InvalidConfig;
        return .{ .key = key, .value = value };
    }
};

/// Returns an owned string so replacing a setting can never invalidate a parsed field.
pub fn readString(a: Allocator, value: []const u8) (Allocator.Error || error{InvalidConfig})![]u8 {
    if (value.len < 2) return error.InvalidConfig;
    if (value[0] == '\'' and value[value.len - 1] == '\'') {
        const content = value[1 .. value.len - 1];
        if (std.mem.findScalar(u8, content, '\'') != null) return error.InvalidConfig;
        return a.dupe(u8, content);
    }
    if (value[0] != '"' or value[value.len - 1] != '"') return error.InvalidConfig;
    const parsed = std.json.parseFromSlice([]const u8, a, value, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidConfig,
    };
    defer parsed.deinit();
    return a.dupe(u8, parsed.value);
}

pub fn boolValue(value: []const u8) error{InvalidConfig}!bool {
    if (std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "false")) return false;
    return error.InvalidConfig;
}

pub fn width(value: []const u8) error{InvalidConfig}!u16 {
    const n = std.fmt.parseInt(u16, value, 10) catch return error.InvalidConfig;
    if (n < 20 or n > 240) return error.InvalidConfig;
    return n;
}
