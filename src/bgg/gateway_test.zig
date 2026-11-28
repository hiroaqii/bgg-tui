const std = @import("std");
const t = std.testing;
const types = @import("types.zig");
const http = @import("transport.zig");

pub fn fixtures(comptime decode: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    const s = scratch.allocator();

    const search = (try decode(a, s, @embedFile("fixtures/search_response.xml"), .{ .search = "Cat" })).search;
    try t.expectEqual(3, search.len);
    try t.expectEqual(13, search[0].id);
    try t.expectEqualStrings("1997", search[1].year);
    const hot = (try decode(a, s, @embedFile("fixtures/hot_response.xml"), .hot)).hot;
    try t.expectEqualStrings("Brass: Birmingham", hot[0].name);
    try t.expectEqual(2, hot[1].hot_rank);
    const collection = (try decode(a, s, @embedFile("fixtures/collection_response.xml"), .{ .collection = "alice" })).collection;
    try t.expectEqual(17, collection[0].status);
    try t.expectEqual(25, collection[0].plays);
    try t.expectEqual(8, collection[0].user_rating);
    try t.expectEqual(64, collection[2].status);
    try t.expectEqual(0, collection[2].rank);
    try t.expectEqual(0, collection[2].user_rating);
    const detail = (try decode(a, s, @embedFile("fixtures/thing_response.xml"), .{ .detail = 13 })).detail;
    try t.expectEqualStrings("CATAN", detail.game.name);
    try t.expectEqual(2.32, detail.game.weight);
    try t.expectEqual(98765, detail.users_rated);
    try t.expectEqualStrings("Klaus Teuber", detail.designers[0]);
    try t.expectEqual(5, detail.poll.rows.len);
    try t.expectEqual(1838, detail.poll.rows[3].best);
    try t.expectEqualStrings("Best with 4 players", detail.poll.best_with);
    try t.expect(std.mem.find(u8, detail.description, "\n\nSetup") != null);
    const stats = (try decode(a, s, @embedFile("fixtures/thing_response.xml"), .{ .stats = &.{13} })).stats;
    try t.expectEqual(389, stats[0].rank);
    const forums = (try decode(a, s, @embedFile("fixtures/forumlist_response.xml"), .{ .forums = 13 })).forums;
    try t.expectEqual(3, forums.len);
    try t.expectEqualStrings("Reviews", forums[0].title);
    const topics = (try decode(a, s, @embedFile("fixtures/forum_response.xml"), .{ .topics = .{ .id = 21, .page = 2 } })).topics;
    try t.expectEqual(2, topics.page);
    try t.expectEqual(3, topics.total_pages);
    try t.expectEqual(15, topics.items[0].num_articles);
    const thread = (try decode(a, s, @embedFile("fixtures/thread_response.xml"), .{ .thread = 1001 })).thread;
    _ = scratch.reset(.free_all);
    try t.expectEqual(3, thread.articles.len);
    try t.expect(std.mem.find(u8, thread.articles[0].body, "I'm") != null);
    try t.expect(std.mem.find(u8, thread.articles[1].body, "Good luck & have fun!") != null);
    try t.expectEqualStrings("CATAN", detail.game.name);

    try t.expectError(error.MalformedXml, decode(a, s, "<items><fake></items>", .hot));
    try t.expectError(error.NotFound, decode(a, s, "<items/>", .{ .detail = 1 }));
    try t.expectError(error.InvalidResponse, decode(a, s, "<items><error message='invalid'/></items>", .hot));
    try t.expectError(error.InvalidResponse, decode(a, s, "<items><item id='0'/></items>", .hot));
    try t.expectEqual(0, (try decode(a, s, "<items/>", .hot)).hot.len);
}

const Response = struct { path: []const u8, status: std.http.Status, body: []const u8 = "", wait: ?[]const u8 = null };
fn serve(server: *std.Io.net.Server, scenarios: []const Response) !void {
    const io = t.io;
    for (scenarios) |scenario| {
        const socket = try server.accept(io);
        defer socket.close(io);
        var read_buf: [2048]u8 = undefined;
        var write_buf: [2048]u8 = undefined;
        var input = socket.reader(io, &read_buf);
        var output = socket.writer(io, &write_buf);
        var srv = std.http.Server.init(&input.interface, &output.interface);
        var req = try srv.receiveHead();
        try t.expectEqualStrings(scenario.path, req.head.target);
        var headers = req.iterateHeaders();
        var authorized = false;
        while (headers.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "authorization"))
                authorized = std.mem.eql(u8, header.value, "Bearer local-only");
        }
        try t.expect(authorized);
        try req.respond(scenario.body, .{
            .status = scenario.status,
            .keep_alive = false,
            .extra_headers = if (scenario.wait) |wait| &.{.{ .name = "Retry-After", .value = wait }} else &.{},
        });
    }
}

pub fn loopback(comptime fetchFrom: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = t.io;
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    const base = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}", .{server.socket.address.getPort()});
    const collection = "/collection?username=a%2Fb%20%26&stats=1";
    const hot = "/hot?type=boardgame";
    const search = "/search?query=a%2Bb&type=boardgame,boardgameexpansion";
    const scenarios = [_]Response{
        .{ .path = collection, .status = .accepted, .wait = "0" },
        .{ .path = collection, .status = .ok, .body = "<items/>" },
        .{ .path = hot, .status = .service_unavailable, .wait = "0" },
        .{ .path = hot, .status = .ok, .body = @embedFile("fixtures/hot_response.xml") },
        .{ .path = search, .status = .forbidden },
        .{ .path = "/thing?id=13&stats=1", .status = .not_found },
        .{ .path = "/thing?id=1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20&stats=1", .status = .ok, .body = "<items/>" },
        .{ .path = "/thing?id=21&stats=1", .status = .ok, .body = @embedFile("fixtures/thing_response.xml") },
        .{ .path = hot, .status = .too_many_requests, .wait = "0" },
        .{ .path = hot, .status = .too_many_requests, .wait = "0" },
        .{ .path = hot, .status = .too_many_requests, .wait = "0" },
        .{ .path = hot, .status = .too_many_requests, .wait = "0" },
        .{ .path = hot, .status = .too_many_requests, .wait = "60" },
    };
    var worker = try io.concurrent(serve, .{ &server, scenarios[0..] });
    defer _ = worker.cancel(io) catch {};
    const budget: std.Io.Duration = .fromSeconds(3);
    try t.expectEqual(0, (try fetchFrom(a, io, base, "local-only", .{ .collection = "a/b &" }, budget)).collection.len);
    try t.expect((try fetchFrom(a, io, base, "local-only", .hot, budget)).hot.len > 1);
    try t.expectError(error.AuthenticationFailed, fetchFrom(a, io, base, "local-only", .{ .search = "a+b" }, budget));
    try t.expectError(error.NotFound, fetchFrom(a, io, base, "local-only", .{ .detail = 13 }, budget));
    var ids: [21]u32 = undefined;
    for (&ids, 1..) |*id, index| id.* = @intCast(index);
    try t.expectEqual(1, (try fetchFrom(a, io, base, "local-only", .{ .stats = &ids }, budget)).stats.len);
    try t.expectError(error.RateLimited, fetchFrom(a, io, base, "local-only", .hot, budget));
    try t.expectError(error.TimedOut, fetchFrom(a, io, base, "local-only", .hot, .fromMilliseconds(150)));
    try worker.await(io);
    try t.expectError(error.AuthenticationFailed, fetchFrom(a, io, base, "bad\r\nheader", .hot, budget));
    try t.expectError(error.InvalidId, http.endpoint(a, .{ .thread = 0 }));
}
