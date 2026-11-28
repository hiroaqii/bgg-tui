//! All authenticated requests go to the fixed API origin. Redirects are refused.
const std = @import("std");
const Query = @import("types.zig").Query;
const max_bytes = @import("document.zig").max_bytes;
pub const origin = "https://boardgamegeek.com/xmlapi2";
const Allocator = std.mem.Allocator;

pub fn endpoint(a: Allocator, query: Query) ![]const u8 {
    return switch (query) {
        .search => |text| if (text.len == 0) error.InvalidSearch else try std.fmt.allocPrint(a, "/search?query={s}&type=boardgame,boardgameexpansion", .{try parameter(a, text)}),
        .hot => "/hot?type=boardgame",
        .detail => |id| try idPath(a, "/thing?id={d}&stats=1", id),
        .collection => |name| if (name.len == 0) error.InvalidUsername else try std.fmt.allocPrint(a, "/collection?username={s}&stats=1", .{try parameter(a, name)}),
        .forums => |id| try idPath(a, "/forumlist?type=thing&id={d}", id),
        .topics => |p| if (p.id == 0 or p.page == 0) error.InvalidId else try std.fmt.allocPrint(a, "/forum?id={d}&page={d}", .{ p.id, p.page }),
        .thread => |id| try idPath(a, "/thread?id={d}", id),
        .stats => |ids| blk: {
            if (ids.len == 0 or ids.len > 20) return error.InvalidBatch;
            var path = std.Io.Writer.Allocating.init(a);
            try path.writer.writeAll("/thing?id=");
            for (ids, 0..) |id, i| {
                if (id == 0) return error.InvalidId;
                if (i != 0) try path.writer.writeByte(',');
                try path.writer.print("{d}", .{id});
            }
            try path.writer.writeAll("&stats=1");
            break :blk path.written();
        },
    };
}

fn idPath(a: Allocator, comptime fmt: []const u8, id: u32) ![]const u8 {
    if (id == 0) return error.InvalidId;
    return std.fmt.allocPrint(a, fmt, .{id});
}

fn parameter(a: Allocator, text: []const u8) ![]const u8 {
    if (text.len > 4096) return error.QueryTooLong;
    const digits = "0123456789ABCDEF";
    var result: std.ArrayList(u8) = .empty;
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-._~", c) != null) {
            try result.append(a, c);
        } else {
            try result.appendSlice(a, &.{ '%', digits[c >> 4], digits[c & 15] });
        }
    }
    return result.items;
}

pub fn get(a: Allocator, client: *std.http.Client, base: []const u8, token: []const u8, query: Query) ![]const u8 {
    if (token.len == 0 or token.len > 8192) return error.AuthenticationFailed;
    for (token) |c| if (c < '!' or c > '~') return error.AuthenticationFailed;
    const uri = try std.Uri.parse(try std.mem.concat(a, u8, &.{ base, try endpoint(a, query) }));
    const auth = try std.fmt.allocPrint(a, "Bearer {s}", .{token});
    const max_attempts: u8 = if (query == .collection) 10 else 4;
    for (0..max_attempts) |attempt| {
        const delay = attempt: {
            var req = try client.request(.GET, uri, .{
                .headers = .{ .authorization = .{ .override = auth }, .accept_encoding = .{ .override = "identity" } },
                .redirect_behavior = .not_allowed,
                .keep_alive = false,
            });
            defer req.deinit();
            try req.sendBodiless();
            var response = try req.receiveHead(&.{});
            const status = @backingInt(response.head.status);
            switch (status) {
                200 => {
                    if (response.head.content_encoding != .identity) return error.UnsupportedEncoding;
                    if (response.head.content_length) |length| {
                        if (length > max_bytes) return error.ResponseTooLarge;
                    }
                    var buffer: [4096]u8 = undefined;
                    return response.reader(&buffer).allocRemaining(a, .limited(max_bytes)) catch |err| switch (err) {
                        error.StreamTooLong => error.ResponseTooLarge,
                        error.ReadFailed => response.bodyErr() orelse error.ReadFailed,
                        else => |e| e,
                    };
                },
                401, 403 => return error.AuthenticationFailed,
                404 => return error.NotFound,
                202 => if (query != .collection or attempt + 1 >= max_attempts) return error.NotReady,
                429 => if (attempt + 1 >= max_attempts) return error.RateLimited,
                500, 502, 503, 504 => if (attempt + 1 >= max_attempts) return error.ServiceUnavailable,
                else => return error.UnexpectedStatus,
            }
            var headers = response.head.iterateHeaders();
            while (headers.next()) |header| {
                if (std.ascii.eqlIgnoreCase(header.name, "retry-after")) {
                    const seconds = std.fmt.parseInt(u32, header.value, 10) catch break;
                    break :attempt seconds;
                }
            }
            break :attempt @as(u32, @intCast(2 * (attempt + 1)));
        };
        try std.Io.sleep(client.io, .fromSeconds(delay), .awake);
    }
    unreachable;
}
