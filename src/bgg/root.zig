//! BGG XML API gateway. The caller owns the response arena. Network buffers,
//! decoded XML trees and credentials are released before the result is published.
const std = @import("std");
const types = @import("types.zig");
const doc = @import("document.zig");
const http = @import("transport.zig");
const games = @import("games.zig");
const forums = @import("forums.zig");
const Allocator = std.mem.Allocator;
pub const Query = types.Query;
pub const Data = types.Data;
pub const Game = types.Game;
pub const Thing = types.Thing;
pub const Poll = types.Poll;
pub const Vote = types.Vote;
pub const Forum = types.Forum;
pub const Topic = types.Topic;
pub const Topics = types.Topics;
pub const Thread = types.Thread;
pub const Article = types.Article;

pub fn fetch(arena: Allocator, io: std.Io, token: []const u8, query: Query) !Data {
    return fetchFrom(arena, io, http.origin, token, query, .fromSeconds(45));
}

fn fetchFrom(arena: Allocator, io: std.Io, base: []const u8, token: []const u8, query: Query, budget: std.Io.Duration) !Data {
    const Event = union(enum) { data: anyerror!Data, deadline: std.Io.Cancelable!void };
    var slots: [2]Event = undefined;
    var select = std.Io.Select(Event).init(io, &slots);
    defer select.cancelDiscard();
    try select.concurrent(.data, load, .{ arena, io, base, token, query });
    try select.concurrent(.deadline, std.Io.sleep, .{ io, budget, .awake });
    return switch (try select.await()) {
        .data => |result| result,
        .deadline => |event| blk: {
            try event;
            break :blk error.TimedOut;
        },
    };
}

fn load(arena: Allocator, io: std.Io, base: []const u8, token: []const u8, query: Query) anyerror!Data {
    var client = std.http.Client{ .allocator = std.heap.smp_allocator, .io = io };
    defer client.deinit();
    if (query != .stats) return one(arena, &client, base, token, query);

    // Each Thing call accepts at most 20 IDs. Share the worker deadline across batches.
    var ids = query.stats;
    var results: std.ArrayList(Game) = .empty;
    while (ids.len != 0) {
        const len = @min(ids.len, 20);
        const data = try one(arena, &client, base, token, .{ .stats = ids[0..len] });
        try results.appendSlice(arena, data.stats);
        ids = ids[len..];
    }
    return .{ .stats = results.items };
}

fn one(arena: Allocator, client: *std.http.Client, base: []const u8, token: []const u8, query: Query) !Data {
    var scratch = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer scratch.deinit();
    const bytes = try http.get(scratch.allocator(), client, base, token, query);
    return decode(arena, scratch.allocator(), bytes, query);
}

fn decode(arena: Allocator, scratch: Allocator, bytes: []const u8, query: Query) !Data {
    const root = try doc.parse(scratch, bytes);
    const tag = switch (query) {
        .forums => "forums",
        .topics => "forum",
        .thread => "thread",
        else => "items",
    };
    if (!std.mem.eql(u8, root.name, tag) or root.child("error").name.len != 0) return error.InvalidResponse;
    return switch (query) {
        .search => .{ .search = try games.list(arena, root, .search) },
        .hot => .{ .hot = try games.list(arena, root, .hot) },
        .stats => .{ .stats = try games.list(arena, root, .stats) },
        .detail => .{ .detail = try games.detail(arena, root) },
        .collection => .{ .collection = try games.list(arena, root, .collection) },
        .forums => .{ .forums = try forums.list(arena, root) },
        .topics => |p| .{ .topics = try forums.topics(arena, root, p.page) },
        .thread => .{ .thread = try forums.thread(arena, root) },
    };
}

test "every BGG endpoint decodes its public model from XML" {
    try @import("gateway_test.zig").fixtures(decode);
}
test "HTTP authentication, query escaping, retries, and deadline use a loopback server" {
    try @import("gateway_test.zig").loopback(fetchFrom);
}
