const std = @import("std");
const types = @import("types.zig");
const doc = @import("document.zig");
const Element = doc.Element;
const Allocator = std.mem.Allocator;
const decodeText = @import("prose.zig").decode;

pub fn list(a: Allocator, root: *const Element, kind: enum { search, hot, stats, collection }) ![]const types.Game {
    var games: std.ArrayList(types.Game) = .empty;
    var items = root.children("item");
    while (items.next()) |item| {
        const id = try item.id(if (kind == .collection) "objectid" else "id");
        const primary = item.named("name", "type", "primary");
        const name = if (primary.name.len == 0) item.child("name") else primary;
        var game: types.Game = .{
            .id = id,
            .name = try a.dupe(u8, name.value()),
            .year = try a.dupe(u8, item.child("yearpublished").value()),
            .thumbnail = try a.dupe(u8, item.child("thumbnail").value()),
            .image = try a.dupe(u8, item.child("image").value()),
        };
        switch (kind) {
            .search => {},
            .hot => game.hot_rank = doc.number(item.attr("rank")),
            .stats => ratings(&game, item.child("statistics").child("ratings")),
            .collection => {
                const score = item.child("stats").child("rating");
                ratings(&game, score);
                game.user_rating = doc.decimal(score.attr("value"));
                game.plays = doc.number(item.child("numplays").value());
                const status = item.child("status");
                const flags = [_][]const u8{ "own", "prevowned", "fortrade", "want", "wanttoplay", "wanttobuy", "wishlist", "preordered" };
                for (flags, 0..) |key, bit| {
                    if (std.mem.eql(u8, status.attr(key), "1")) game.status |= @as(u8, 1) << @intCast(bit);
                }
            },
        }
        try games.append(a, game);
    }
    return games.items;
}

fn ratings(game: *types.Game, el: *const Element) void {
    game.rating = doc.decimal(el.child("average").value());
    game.geek_rating = doc.decimal(el.child("bayesaverage").value());
    game.weight = doc.decimal(el.child("averageweight").value());
    game.rank = doc.number(el.child("ranks").named("rank", "name", "boardgame").value());
}

pub fn detail(a: Allocator, root: *const Element) !types.Thing {
    const item = root.child("item");
    if (item.name.len == 0) return error.NotFound;
    const games = try list(a, root, .stats);
    const stats = item.child("statistics").child("ratings");
    return .{
        .game = games[0],
        .description = try decodeText(a, item.child("description").content),
        .min_players = doc.number(item.child("minplayers").value()),
        .max_players = doc.number(item.child("maxplayers").value()),
        .playing_time = doc.number(item.child("playingtime").value()),
        .min_play_time = doc.number(item.child("minplaytime").value()),
        .max_play_time = doc.number(item.child("maxplaytime").value()),
        .min_age = doc.number(item.child("minage").value()),
        .users_rated = doc.number(stats.child("usersrated").value()),
        .owned = doc.number(stats.child("owned").value()),
        .num_comments = doc.number(stats.child("numcomments").value()),
        .num_weights = doc.number(stats.child("numweights").value()),
        .stddev = doc.decimal(stats.child("stddev").value()),
        .median = doc.decimal(stats.child("median").value()),
        .designers = try links(a, item, "boardgamedesigner"),
        .artists = try links(a, item, "boardgameartist"),
        .publishers = try links(a, item, "boardgamepublisher"),
        .categories = try links(a, item, "boardgamecategory"),
        .mechanics = try links(a, item, "boardgamemechanic"),
        .poll = try playerVotes(a, item),
    };
}

fn links(a: Allocator, item: *const Element, kind: []const u8) ![]const []const u8 {
    var values: std.ArrayList([]const u8) = .empty;
    var it = item.children("link");
    while (it.next()) |link| {
        if (std.mem.eql(u8, link.attr("type"), kind)) try values.append(a, try a.dupe(u8, link.value()));
    }
    return values.items;
}

fn playerVotes(a: Allocator, item: *const Element) !types.Poll {
    const poll = item.named("poll", "name", "suggested_numplayers");
    const summary = item.named("poll-summary", "name", "suggested_numplayers");
    var rows: std.ArrayList(types.Vote) = .empty;
    var it = poll.children("results");
    while (it.next()) |entry| {
        try rows.append(a, .{
            .players = try a.dupe(u8, entry.attr("numplayers")),
            .best = doc.number(entry.named("result", "value", "Best").attr("numvotes")),
            .recommended = doc.number(entry.named("result", "value", "Recommended").attr("numvotes")),
            .not_recommended = doc.number(entry.named("result", "value", "Not Recommended").attr("numvotes")),
        });
    }
    // BGG uses three m's in its recommended-with attribute.
    var rec = summary.named("result", "name", "recommmendedwith").value();
    if (rec.len == 0) rec = summary.named("result", "name", "recommendedwith").value();
    return .{
        .total_votes = doc.number(poll.attr("totalvotes")),
        .best_with = try a.dupe(u8, summary.named("result", "name", "bestwith").value()),
        .recommended_with = try a.dupe(u8, rec),
        .rows = rows.items,
    };
}
