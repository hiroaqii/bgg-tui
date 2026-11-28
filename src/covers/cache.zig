//! Cache files are addressed by their complete URL. Downloads use no API
//! credentials and only publish a validated, complete response via rename.
const std = @import("std");
const builtin = @import("builtin");
const graphics = @import("chasen_graphics");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const max_bytes = 16 * 1024 * 1024;
const max_entries = 128;
const max_cache_bytes = 128 * 1024 * 1024;

pub const Format = enum { png, jpeg, webp, unknown };
pub fn format(url: []const u8) Format {
    const uri = std.Uri.parse(url) catch return .unknown;
    if (!(std.ascii.eqlIgnoreCase(uri.scheme, "https") or std.ascii.eqlIgnoreCase(uri.scheme, "http")) or uri.host == null or uri.user != null or uri.password != null) return .unknown;
    const file = switch (uri.path) {
        inline else => |path| path,
    };
    const ext = std.fs.path.extension(file);
    if (std.ascii.eqlIgnoreCase(ext, ".png")) return .png;
    if (std.ascii.eqlIgnoreCase(ext, ".jpg") or std.ascii.eqlIgnoreCase(ext, ".jpeg")) return .jpeg;
    if (std.ascii.eqlIgnoreCase(ext, ".webp")) return .webp;
    return .unknown;
}

pub fn directory(a: Allocator, env: ?*const std.process.Environ.Map) !?[]const u8 {
    const vars = env orelse return null;
    if (vars.get("XDG_CACHE_HOME")) |path| {
        if (std.fs.path.isAbsolute(path)) return try std.fs.path.join(a, &.{ path, "bgg-tui", "covers" });
    }
    const home = vars.get("HOME") orelse return null;
    if (!std.fs.path.isAbsolute(home)) return null;
    return try std.fs.path.join(a, &.{ home, if (builtin.os.tag == .macos) "Library/Caches" else ".cache", "bgg-tui", "covers" });
}

pub fn filePath(a: Allocator, root: []const u8, url: []const u8) ![]const u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(url, &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    const filename = hex ++ ".img".*;
    return std.fs.path.join(a, &.{ root, &filename });
}

pub fn exists(io: Io, path: []const u8) bool {
    const stat = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch return false;
    return stat.kind == .file and stat.size > 0 and stat.size <= max_bytes;
}

pub fn fetch(a: Allocator, io: Io, url: []const u8, path: []const u8) !void {
    if (exists(io, path)) return;
    const Event = union(enum) { done: anyerror!void, timeout: Io.Cancelable!void };
    var buffer: [2]Event = undefined;
    var race = Io.Select(Event).init(io, &buffer);
    defer race.cancelDiscard();
    try race.concurrent(.done, download, .{ a, io, url, path });
    try race.concurrent(.timeout, Io.sleep, .{ io, Io.Duration.fromSeconds(30), .awake });
    switch (try race.await()) {
        .done => |result| try result,
        .timeout => |elapsed| {
            try elapsed;
            return error.TimedOut;
        },
    }
}

fn download(a: Allocator, io: Io, url: []const u8, path: []const u8) anyerror!void {
    var client: std.http.Client = .{ .io = io, .allocator = a };
    defer client.deinit();
    const uri = try std.Uri.parse(url);
    var request = try client.request(.GET, uri, .{
        .redirect_behavior = @fromBackingInt(@intCast(3)),
        .keep_alive = false,
        .headers = .{ .accept_encoding = .{ .override = "identity" } },
    });
    defer request.deinit();
    try request.sendBodiless();
    var redirect_buf: [8192]u8 = undefined;
    var response = try request.receiveHead(&redirect_buf);
    if (response.head.status != .ok) return error.ImageRequestFailed;
    if (response.head.content_encoding != .identity) return error.UnsupportedEncoding;
    if ((response.head.content_length orelse 0) > max_bytes) return error.ImageTooLarge;
    var buf: [4096]u8 = undefined;
    const bytes = response.reader(&buf).allocRemaining(a, .limited(max_bytes)) catch |err| switch (err) {
        error.StreamTooLong => return error.ImageTooLarge,
        error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
        else => return err,
    };
    defer a.free(bytes);
    try publish(io, path, bytes);
    // Publication already succeeded. An inaccessible old file should not
    // make the selected cover disappear.
    trim(a, io, path) catch |err| {
        if (err == error.Canceled) return error.Canceled;
    };
}

fn publish(io: Io, path: []const u8, bytes: []const u8) !void {
    if (bytes.len > max_bytes) return error.ImageTooLarge;
    const dims = switch (graphics.image.detectSourceFormat(bytes)) {
        .png => png: {
            // Cover PNGs use the terminal's full PNG decoder. Check for the
            // final IEND chunk so that a truncated transfer is never published.
            if (!std.mem.endsWith(u8, bytes, &.{ 0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xae, 0x42, 0x60, 0x82 })) return error.InvalidImage;
            break :png (try graphics.image.pngInfo(bytes)).dimensions;
        },
        .jpeg => jpeg: {
            if (!std.mem.endsWith(u8, bytes, &.{ 0xff, 0xd9 })) return error.InvalidImage;
            break :jpeg (try graphics.image.jpegInfo(bytes)).dimensions;
        },
        else => return error.UnsupportedFormat,
    };
    if (dims.width == 0 or dims.height == 0 or dims.width > 65535 or dims.height > 65535 or @as(u64, dims.width) * dims.height > 16 * 1024 * 1024) return error.ImageTooLarge;

    var file = try Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, bytes);
    try file.replace(io);
}

const Record = struct {
    name: [68]u8,
    size: u64,
    mtime: i96,

    fn older(_: void, left: Record, right: Record) bool {
        return left.mtime < right.mtime;
    }
};

/// Other files, outstanding temporary downloads and the image just published
/// are excluded from eviction. Concurrent writers publish by atomic rename.
fn trim(a: Allocator, io: Io, current: []const u8) !void {
    const parent = std.fs.path.dirname(current) orelse return;
    var dir = try Io.Dir.cwd().openDir(io, parent, .{ .iterate = true });
    defer dir.close(io);
    var entries: std.ArrayList(Record) = .empty;
    defer entries.deinit(a);
    var total: u64 = 0;
    var iter = dir.iterate();
    while (try iter.next(io)) |item| {
        if (item.kind != .file or item.name.len != 68 or !std.mem.endsWith(u8, item.name, ".img")) continue;
        if (!isDigest(item.name[0..64])) continue;
        const stat = dir.statFile(io, item.name, .{ .follow_symlinks = false }) catch continue;
        if (stat.kind != .file) continue;
        total +|= stat.size;
        try entries.append(a, .{ .name = item.name[0..68].*, .size = stat.size, .mtime = stat.mtime.toNanoseconds() });
    }
    if (total <= max_cache_bytes and entries.items.len <= max_entries) return;
    std.mem.sort(Record, entries.items, {}, Record.older);
    var count = entries.items.len;
    for (entries.items) |entry| {
        if (total <= max_cache_bytes and count <= max_entries) break;
        if (std.mem.eql(u8, &entry.name, std.fs.path.basename(current))) continue;
        dir.deleteFile(io, &entry.name) catch continue;
        total -= entry.size;
        count -= 1;
    }
}

fn isDigest(name: []const u8) bool {
    for (name) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

test "query-bearing formats and authenticated URLs are classified before download" {
    try std.testing.expectEqual(Format.jpeg, format("https://cdn.example/image.JPEG?w=40"));
    try std.testing.expectEqual(Format.webp, format("https://cdn.example/image.webp"));
    try std.testing.expectEqual(Format.unknown, format("https://user:token@cdn.example/image.png"));
    try std.testing.expectEqual(Format.unknown, format("https://cdn.example/image?id=.png"));
}

test "a bounded image download publishes one file without forwarding credentials; cache hits need no server" {
    const t = std.testing;
    const a = t.allocator;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &path_buffer);
    const root = path_buffer[0..len];
    const address = Io.net.IpAddress{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    const url = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}/cover.png", .{server.socket.address.getPort()});
    defer a.free(url);
    const path = try filePath(a, root, url);
    defer a.free(path);

    var image = try graphics.image.DecodedImage.init(a, 1, 1, .png);
    defer image.deinit(a);
    image.pixels[0] = .{ .rgb = .{ .r = 60, .g = 70, .b = 80 } };
    const png = try graphics.image.encodePngRgbaAlloc(a, &image);
    defer a.free(png);

    const Serve = struct {
        fn one(sock: *Io.net.Server, body: []const u8) !void {
            const stream = try sock.accept(t.io);
            defer stream.close(t.io);
            var incoming: [2048]u8 = undefined;
            var outgoing: [2048]u8 = undefined;
            var reader = stream.reader(t.io, &incoming);
            var writer = stream.writer(t.io, &outgoing);
            var http = std.http.Server.init(&reader.interface, &writer.interface);
            var req = try http.receiveHead();
            var it = req.iterateHeaders();
            while (it.next()) |h| try t.expect(!std.ascii.eqlIgnoreCase(h.name, "authorization"));
            try req.respond(body, .{ .keep_alive = false });
        }
    };
    var worker = try io.concurrent(Serve.one, .{ &server, @as([]const u8, png) });
    defer _ = worker.cancel(io) catch {};
    try fetch(a, io, url, path);
    try worker.await(io);
    const saved = try tmp.dir.readFileAlloc(io, std.fs.path.basename(path), a, .limited(max_bytes));
    defer a.free(saved);
    try t.expectEqualSlices(u8, png, saved);
    try t.expectError(error.InvalidImage, publish(io, path, png[0 .. png.len - 1]));
    try fetch(a, io, url, path);
}

test "cache eviction preserves the current file and unrelated directory entries" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(t.io, &path_buffer);
    const root = path_buffer[0..len];
    try tmp.dir.writeFile(t.io, .{ .sub_path = "note.txt", .data = "keep" });
    var current: []const u8 = "";
    defer t.allocator.free(current);
    for (0..max_entries + 1) |i| {
        var id: [8]u8 = undefined;
        const url = try std.fmt.bufPrint(&id, "{d}", .{i});
        const path = try filePath(t.allocator, root, url);
        t.allocator.free(current);
        current = path;
        try tmp.dir.writeFile(t.io, .{ .sub_path = std.fs.path.basename(current), .data = "x" });
    }
    try trim(t.allocator, t.io, current);
    try t.expect(exists(t.io, current));
    try tmp.dir.access(t.io, "note.txt", .{});
    var dir = try tmp.dir.openDir(t.io, ".", .{ .iterate = true });
    defer dir.close(t.io);
    var iterator = dir.iterate();
    var entries: usize = 0;
    while (try iterator.next(t.io)) |entry| {
        if (std.mem.endsWith(u8, entry.name, ".img")) entries += 1;
    }
    try t.expectEqual(max_entries, entries);
}
