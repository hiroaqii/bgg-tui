const std = @import("std");
const types = @import("types.zig");
const doc = @import("document.zig");
const decodeText = @import("prose.zig").decode;
const Allocator = std.mem.Allocator;

pub fn list(a: Allocator, root: *const doc.Element) ![]const types.Forum {
    var results: std.ArrayList(types.Forum) = .empty;
    var it = root.children("forum");
    while (it.next()) |el| try results.append(a, .{
        .id = try el.id("id"),
        .title = try a.dupe(u8, el.attr("title")),
        .description = try a.dupe(u8, el.attr("description")),
        .num_threads = doc.number(el.attr("numthreads")),
        .num_posts = doc.number(el.attr("numposts")),
        .last_post_date = try a.dupe(u8, el.attr("lastpostdate")),
    });
    return results.items;
}

pub fn topics(a: Allocator, root: *const doc.Element, page: u32) !types.Topics {
    var results: std.ArrayList(types.Topic) = .empty;
    var it = root.child("threads").children("thread");
    while (it.next()) |el| try results.append(a, .{
        .id = try el.id("id"),
        .subject = try a.dupe(u8, el.attr("subject")),
        .author = try a.dupe(u8, el.attr("author")),
        .num_articles = doc.number(el.attr("numarticles")),
        .post_date = try a.dupe(u8, el.attr("postdate")),
        .last_post_date = try a.dupe(u8, el.attr("lastpostdate")),
    });
    const count = doc.number(root.attr("numthreads"));
    return .{ .items = results.items, .page = page, .total_pages = @max(1, std.math.divCeil(u32, count, 50) catch unreachable) };
}

pub fn thread(a: Allocator, root: *const doc.Element) !types.Thread {
    var results: std.ArrayList(types.Article) = .empty;
    var it = root.child("articles").children("article");
    while (it.next()) |el| try results.append(a, .{
        .id = try el.id("id"),
        .username = try a.dupe(u8, el.attr("username")),
        .post_date = try a.dupe(u8, el.attr("postdate")),
        .body = try decodeText(a, el.child("body").content),
    });
    return .{
        .id = try root.id("id"),
        .subject = try a.dupe(u8, root.child("subject").content),
        .articles = results.items,
    };
}
