//! Configuration values outlive text inputs and worker snapshots. Store owns
//! the path and user-entered strings; option values point to the choice table.
const std = @import("std");
const builtin = @import("builtin");
const format = @import("config/format.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Env = std.process.Environ.Map;
const eql = std.mem.eql;
const max_config_bytes = 256 * 1024;

pub const TextField = enum { token, username, theme, transition, selection, border, density, date_format, image_protocol };
pub const statuses = [_][]const u8{ "owned", "prev_owned", "for_trade", "want", "want_to_play", "want_to_buy", "wishlist", "preordered" };

pub fn choices(field: TextField) []const []const u8 {
    return switch (field) {
        .theme => &.{ "default", "blue", "red", "purple", "pink", "yellow", "orange", "matcha", "mono" },
        .transition => &.{ "none", "fade", "glitch", "code-rain", "dissolve", "sweep", "spiral", "warp", "scanline", "iris", "shutter", "lines", "lines-cross", "random" },
        .selection => &.{ "none", "invert", "wave", "blink", "glitch", "scan" },
        .border => &.{ "none", "rounded", "thick", "double", "block", "dots" },
        .density => &.{ "compact", "normal", "comfortable", "relaxed" },
        .date_format => &.{ "yyyy-mm-dd", "yyyy/mm/dd", "relative", "YYYY-MM-DD" },
        .image_protocol => &.{ "auto", "kitty", "off" },
        .token, .username => &.{},
    };
}

pub const Store = struct {
    allocator: Allocator,
    path: ?[]const u8 = null,
    token: []const u8 = "",
    // When an environment override is active, saving unrelated preferences must
    // preserve the on-disk credential. Explicit token edits replace it.
    disk_token: ?[]const u8 = null,
    username: []const u8 = "",
    status_mask: u8 = 0,
    show_images: bool = true,
    list_width: u16 = 40,
    thread_width: u16 = 90,
    detail_width: u16 = 90,
    theme: []const u8 = "default",
    transition: []const u8 = "none",
    selection: []const u8 = "none",
    border: []const u8 = "rounded",
    density: []const u8 = "normal",
    date_format: []const u8 = "yyyy-mm-dd",
    image_protocol: []const u8 = "auto",

    pub fn defaults(allocator: Allocator) Store {
        return .{ .allocator = allocator };
    }

    pub fn load(a: Allocator, io: Io, env: *const Env) !Store {
        const path = try resolvePath(a, env);
        errdefer if (path) |p| a.free(p);
        var store = if (path) |p| try loadFile(a, io, .cwd(), p) else defaults(a);
        errdefer store.deinit();
        if (settingEnv(env, "BGG_TUI_API_TOKEN") orelse settingEnv(env, "BGG_API_TOKEN")) |effective| {
            const copy = try a.dupe(u8, effective);
            store.disk_token = store.token;
            store.token = copy;
        }
        store.path = path;
        return store;
    }

    pub fn deinit(self: *Store) void {
        if (self.path) |path| self.allocator.free(path);
        self.allocator.free(self.token);
        self.allocator.free(self.username);
        if (self.disk_token) |token| self.allocator.free(token);
        self.* = undefined;
    }

    pub fn setToken(self: *Store, value: []const u8) !void {
        try self.setText(.token, value);
    }

    /// Publish a credential to the session only after persistence succeeds.
    pub fn saveToken(self: *Store, io: Io, value: []const u8) !void {
        var updated = self.*;
        updated.token = "";
        updated.disk_token = null;
        try updated.setToken(value);
        errdefer self.allocator.free(updated.token);
        try updated.save(io);
        self.allocator.free(self.token);
        if (self.disk_token) |old| self.allocator.free(old);
        self.token = updated.token;
        self.disk_token = null;
    }

    pub fn setText(self: *Store, field: TextField, value: []const u8) (Allocator.Error || error{InvalidConfig})!void {
        const text = format.trim(value);
        switch (field) {
            .username, .token => {
                for (text) |c| if (std.ascii.isControl(c)) return error.InvalidConfig;
                if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidConfig;
                const dest = if (field == .token) &self.token else &self.username;
                const copy = try self.allocator.dupe(u8, text);
                self.allocator.free(dest.*);
                dest.* = copy;
                if (field == .token) {
                    if (self.disk_token) |old| self.allocator.free(old);
                    self.disk_token = null;
                }
            },
            inline else => |choice| {
                for (choices(choice)) |canonical| {
                    if (eql(u8, canonical, text)) {
                        @field(self, @tagName(choice)) = canonical;
                        return;
                    }
                }
                return error.InvalidConfig;
            },
        }
    }

    pub fn save(self: *const Store, io: Io) !void {
        const path = self.path orelse return;
        try self.saveTo(io, .cwd(), path);
    }

    fn saveTo(self: *const Store, io: Io, dir: Io.Dir, path: []const u8) !void {
        for ([_]u16{ self.list_width, self.thread_width, self.detail_width }) |size| {
            if (size < 20 or size > 240) return error.InvalidConfig;
        }
        var file = try dir.createFileAtomic(io, path, atomic_options);
        defer file.deinit(io);
        var buf: [1024]u8 = undefined;
        var output = file.file.writer(io, &buf);
        const w = &output.interface;
        try w.writeAll("[api]\n");
        try writeText(w, "token", self.disk_token orelse self.token);
        try w.print("\n[display]\nshow_images = {}\n", .{self.show_images});
        try writeText(w, "image_protocol", self.image_protocol);
        try w.print("list_width = {d}\nthread_width = {d}\ndetail_width = {d}\n", .{ self.list_width, self.thread_width, self.detail_width });
        try w.writeAll("\n[collection]\n");
        try writeText(w, "default_username", self.username);
        try w.writeAll("status_filter = [");
        var first = true;
        for (statuses, 0..) |name, i| {
            if (self.status_mask & (@as(u8, 1) << @intCast(i)) == 0) continue;
            if (!first) try w.writeAll(", ");
            try std.json.Stringify.value(name, .{}, w);
            first = false;
        }
        try w.writeAll("]\n\n[interface]\n");
        for (interface_fields) |entry| {
            const field_value = switch (entry.field) {
                inline else => |field| @field(self, @tagName(field)),
            };
            try writeText(w, entry.key, field_value);
        }
        try w.flush();
        try file.replace(io);
    }
};

const atomic_options = Io.Dir.CreateFileAtomicOptions{
    .replace = true,
    .make_path = true,
    .permissions = if (@hasDecl(Io.File.Permissions, "fromMode")) .fromMode(0o600) else .default_file,
};
const interface_fields = [_]struct { key: []const u8, field: TextField }{
    .{ .key = "color_theme", .field = .theme },    .{ .key = "transition", .field = .transition },
    .{ .key = "selection", .field = .selection },  .{ .key = "border_style", .field = .border },
    .{ .key = "list_density", .field = .density }, .{ .key = "date_format", .field = .date_format },
};

fn writeText(w: *Io.Writer, key: []const u8, value: []const u8) !void {
    try w.print("{s} = ", .{key});
    try std.json.Stringify.value(value, .{}, w);
    try w.writeByte('\n');
}

fn settingEnv(env: *const Env, key: []const u8) ?[]const u8 {
    const value = format.trim(env.get(key) orelse return null);
    return if (value.len == 0) null else value;
}

fn resolvePath(a: Allocator, env: *const Env) !?[]const u8 {
    if (settingEnv(env, "BGG_TUI_CONFIG_PATH")) |override| return try a.dupe(u8, override);
    const file = "bgg-tui/config.toml";
    if (builtin.os.tag == .windows)
        return try Io.Dir.path.join(a, &.{ settingEnv(env, "APPDATA") orelse return null, file });
    if (builtin.os.tag == .macos)
        return try Io.Dir.path.join(a, &.{ settingEnv(env, "HOME") orelse return null, "Library/Application Support", file });
    if (settingEnv(env, "XDG_CONFIG_HOME")) |base| {
        if (Io.Dir.path.isAbsolute(base)) return try Io.Dir.path.join(a, &.{ base, file });
    }
    return try Io.Dir.path.join(a, &.{ settingEnv(env, "HOME") orelse return null, ".config", file });
}

fn loadFile(a: Allocator, io: Io, dir: Io.Dir, path: []const u8) !Store {
    const bytes = dir.readFileAlloc(io, path, a, .limited(max_config_bytes)) catch |err| switch (err) {
        error.FileNotFound => return Store.defaults(a),
        else => return err,
    };
    defer a.free(bytes);
    return parse(a, bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidConfig => {
            // Keep the full damaged input for inspection before it is replaced by a future save.
            const backup_name = try std.fmt.allocPrint(a, "{s}.broken", .{path});
            defer a.free(backup_name);
            backup(io, dir, backup_name, bytes) catch |failure| switch (failure) {
                error.Canceled => return failure,
                else => {},
            };
            var store = Store.defaults(a);
            errdefer store.deinit();
            try recoverToken(&store, bytes);
            return store;
        },
    };
}

fn backup(io: Io, dir: Io.Dir, path: []const u8, bytes: []const u8) !void {
    var out = try dir.createFileAtomic(io, path, atomic_options);
    defer out.deinit(io);
    try out.file.writeStreamingAll(io, bytes);
    try out.replace(io);
}

const Section = enum { api, display, collection, interface };
const ParseError = Allocator.Error || error{InvalidConfig};

fn parse(a: Allocator, input: []const u8) ParseError!Store {
    var store = Store.defaults(a);
    errdefer store.deinit();
    var section: ?Section = null;
    var legacy_owned = false;
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |raw| {
        const line = format.withoutComment(raw);
        if (line.len == 0) continue;
        if (line[0] == '[') {
            if (line[line.len - 1] != ']') return error.InvalidConfig;
            section = std.meta.stringToEnum(Section, format.trim(line[1 .. line.len - 1])) orelse return error.InvalidConfig;
            continue;
        }
        const pair = try format.Pair.parse(line);
        switch (section orelse return error.InvalidConfig) {
            .api => {
                if (!eql(u8, pair.key, "token")) return error.InvalidConfig;
                try parseText(&store, .token, pair.value);
            },
            .interface => {
                for (interface_fields) |entry| {
                    if (eql(u8, entry.key, pair.key)) {
                        try parseText(&store, entry.field, pair.value);
                        break;
                    }
                } else return error.InvalidConfig;
            },
            .display => {
                if (eql(u8, pair.key, "image_protocol")) {
                    try parseText(&store, .image_protocol, pair.value);
                } else if (eql(u8, pair.key, "show_images")) {
                    store.show_images = try format.boolValue(pair.value);
                } else if (eql(u8, pair.key, "list_width")) {
                    store.list_width = try format.width(pair.value);
                } else if (eql(u8, pair.key, "detail_width")) {
                    store.detail_width = try format.width(pair.value);
                } else if (eql(u8, pair.key, "thread_width")) {
                    store.thread_width = try format.width(pair.value);
                } else return error.InvalidConfig;
            },
            .collection => {
                if (eql(u8, pair.key, "default_username")) {
                    try parseText(&store, .username, pair.value);
                } else if (eql(u8, pair.key, "show_only_owned")) {
                    legacy_owned = try format.boolValue(pair.value);
                } else if (eql(u8, pair.key, "status_filter")) {
                    store.status_mask = try readStatusMask(a, pair.value);
                } else return error.InvalidConfig;
            },
        }
    }
    if (legacy_owned and store.status_mask == 0) store.status_mask = 1;
    return store;
}

fn parseText(store: *Store, field: TextField, encoded: []const u8) ParseError!void {
    const decoded = try format.readString(store.allocator, encoded);
    defer store.allocator.free(decoded);
    // Go offered these formats in its pickers. Preserve their date ordering
    // on unrelated saves, while exposing the Zig picker's original choices.
    if (field == .date_format) {
        for ([_][]const u8{ "MM/DD/YYYY", "DD/MM/YYYY" }) |legacy| {
            if (eql(u8, decoded, legacy)) {
                store.date_format = legacy;
                return;
            }
        }
    }
    if (field == .theme and eql(u8, decoded, "green")) {
        store.theme = "matcha";
        return;
    }
    try store.setText(field, decoded);
}

fn readStatusMask(a: Allocator, raw: []const u8) ParseError!u8 {
    if (raw.len < 2 or raw[0] != '[' or raw[raw.len - 1] != ']') return error.InvalidConfig;
    const contents = format.trim(raw[1 .. raw.len - 1]);
    if (contents.len == 0) return 0;
    var items = std.mem.splitScalar(u8, contents, ',');
    var mask: u8 = 0;
    while (items.next()) |item| {
        const value = try format.readString(a, format.trim(item));
        defer a.free(value);
        for (statuses, 0..) |name, i| {
            if (eql(u8, name, value)) {
                mask |= @as(u8, 1) << @intCast(i);
                break;
            }
        } else return error.InvalidConfig;
    }
    return mask;
}

fn recoverToken(store: *Store, bytes: []const u8) Allocator.Error!void {
    var in_api = false;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = format.withoutComment(raw);
        if (line.len == 0) continue;
        if (line[0] == '[') {
            in_api = eql(u8, line, "[api]");
        } else if (in_api) {
            const pair = format.Pair.parse(line) catch continue;
            if (eql(u8, pair.key, "token")) parseText(store, .token, pair.value) catch |err| switch (err) {
                error.InvalidConfig => continue,
                error.OutOfMemory => return error.OutOfMemory,
            };
        }
    }
}

test "settings survive save, including a Go status array and quoted strings" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    var initial = try parse(a,
        \\[collection]
        \\default_username = 'Café #1' # trailing comment
        \\status_filter = ["owned", "want_to_buy"]
        \\show_only_owned = true
        \\[interface]
        \\color_theme = "matcha"
    );
    defer initial.deinit();
    try std.testing.expectEqual(@as(u8, 0b100001), initial.status_mask);
    try initial.setToken("key#\"value");
    initial.detail_width = 125;
    try initial.saveTo(io, dir.dir, "nested/settings.toml");
    var again = try loadFile(a, io, dir.dir, "nested/settings.toml");
    defer again.deinit();
    try std.testing.expectEqualStrings("Café #1", again.username);
    try std.testing.expectEqualStrings(initial.token, again.token);
    try std.testing.expectEqualStrings("matcha", again.theme);
    try std.testing.expectEqual(initial.status_mask, again.status_mask);
    try std.testing.expectEqual(@as(u16, 125), again.detail_width);

    var legacy = try parse(a, "[collection]\nshow_only_owned = true\n");
    defer legacy.deinit();
    try std.testing.expectEqual(@as(u8, 1), legacy.status_mask);
}

test "legacy Go color and date preferences preserve the entire configuration on load and save" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    for ([_][]const u8{ "MM/DD/YYYY", "DD/MM/YYYY" }) |date| {
        const bytes = try std.fmt.allocPrint(a, "[api]\ntoken = 'credential'\n[display]\nlist_width = 101\n" ++
            "[collection]\ndefault_username = 'alice'\n[interface]\ncolor_theme = 'green'\ndate_format = '{s}'\n", .{date});
        defer a.free(bytes);
        try dir.dir.writeFile(io, .{ .sub_path = "settings.toml", .data = bytes });
        var store = try loadFile(a, io, dir.dir, "settings.toml");
        defer store.deinit();
        try std.testing.expectEqualStrings("matcha", store.theme);
        try store.saveTo(io, dir.dir, "settings.toml");
        var saved = try loadFile(a, io, dir.dir, "settings.toml");
        defer saved.deinit();
        try std.testing.expectEqualStrings(date, saved.date_format);
        try std.testing.expectEqualStrings("alice", saved.username);
        try std.testing.expectEqualStrings("credential", saved.token);
        try std.testing.expectEqual(@as(u16, 101), saved.list_width);
        try std.testing.expectError(error.FileNotFound, dir.dir.access(io, "settings.toml.broken", .{}));
    }
}

test "broken settings recover only the API credential and keep original bytes" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    const invalid = "[api]\ntoken = \"recover-me\"\n[display]\nlist_width = 4\n";
    try dir.dir.writeFile(io, .{ .sub_path = "config.toml", .data = invalid });
    var cfg = try loadFile(a, io, dir.dir, "config.toml");
    defer cfg.deinit();
    try std.testing.expectEqualStrings("recover-me", cfg.token);
    try std.testing.expectEqual(@as(u16, 40), cfg.list_width);
    const saved = try dir.dir.readFileAlloc(io, "config.toml.broken", a, .limited(max_config_bytes));
    defer a.free(saved);
    try std.testing.expectEqualStrings(invalid, saved);
}

test "environment precedence and session credentials do not overwrite the file token" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var env = Env.init(a);
    defer env.deinit();
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    try dir.dir.writeFile(io, .{ .sub_path = "settings.toml", .data = "[api]\ntoken = \"file-token\"\n" });
    const path = try dir.dir.realPathFileAlloc(io, "settings.toml", a);
    defer a.free(path);
    try env.put("BGG_TUI_CONFIG_PATH", path);
    try env.put("BGG_API_TOKEN", "fallback");
    try env.put("BGG_TUI_API_TOKEN", "session");
    var cfg = try Store.load(a, io, &env);
    defer cfg.deinit();
    try std.testing.expectEqualStrings("session", cfg.token);
    try cfg.setText(.username, "new-user");
    try cfg.save(io);
    var persisted = try loadFile(a, io, dir.dir, "settings.toml");
    defer persisted.deinit();
    try std.testing.expectEqualStrings("file-token", persisted.token);
    try std.testing.expectEqualStrings("new-user", persisted.username);
    try cfg.setToken("deliberately-changed");
    try cfg.save(io);
    var changed = try loadFile(a, io, dir.dir, "settings.toml");
    defer changed.deinit();
    try std.testing.expectEqualStrings("deliberately-changed", changed.token);
}

test "no settings directory allows a session-only token" {
    const a = std.testing.allocator;
    var env = Env.init(a);
    defer env.deinit();
    try env.put("BGG_API_TOKEN", "test-token");
    var cfg = try Store.load(a, std.testing.io, &env);
    defer cfg.deinit();
    try std.testing.expect(cfg.path == null);
    try std.testing.expectEqualStrings("test-token", cfg.token);
    try cfg.save(std.testing.io);
}
