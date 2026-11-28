//! Build the detail document in reading order. Labels and values are styled separately.
const std = @import("std");
const bgg = @import("../../bgg/types.zig");
const Document = @import("../../widgets/document.zig").Document;
const plain = @import("../../widgets/markup.zig").plain;
const chasen = @import("chasen");

const value_col = 13;
pub fn build(doc: *Document, thing: bgg.Thing, width: u16) !void {
    const game = thing.game;
    try doc.add(.{ .label = game.name });
    try doc.add(.{});
    try field(doc, "Year", if (game.year.len > 0) game.year else "N/A");
    if (game.rating > 0) {
        const deviation = if (thing.stddev > 0) try doc.fmt(", σ {d:.2}", .{thing.stddev}) else "";
        const median = if (thing.median > 0) try doc.fmt(" median {d:.2}", .{thing.median}) else "";
        try field(doc, "Rating", try doc.fmt("{d:.2} ({s} votes{s}){s}", .{ game.rating, try grouped(doc, thing.users_rated), deviation, median }));
    } else try field(doc, "Rating", "N/A");
    if (game.geek_rating > 0) try field(doc, "Geek Rating", try doc.fmt("{d:.2}", .{game.geek_rating}));
    try field(doc, "Rank", if (game.rank > 0) try doc.fmt("#{s}", .{try grouped(doc, game.rank)}) else "Not Ranked");
    if (thing.max_players > 0) {
        const players = try range(doc, thing.min_players, thing.max_players);
        const value = if (thing.poll.recommended_with.len > 0)
            try doc.fmt("{s}  ({s})", .{ players, thing.poll.recommended_with })
        else
            players;
        try field(doc, "Players", value);
    } else try field(doc, "Players", "N/A");
    if (thing.poll.rows.len > 0) try pollTable(doc, thing.poll);
    if (thing.playing_time > 0 or thing.max_play_time > 0) {
        const time = if (thing.max_play_time > 0) try range(doc, thing.min_play_time, thing.max_play_time) else try doc.fmt("{d}", .{thing.playing_time});
        try field(doc, "Time", try doc.fmt("{s} min", .{time}));
    } else try field(doc, "Time", "N/A");
    if (game.weight > 0) {
        const labels = [_][]const u8{ "Light", "Medium Light", "Medium", "Medium Heavy", "Heavy" };
        const index: usize = @intFromFloat(@floor(std.math.clamp(game.weight, 0, 4)));
        const ballots = if (thing.num_weights > 0) try doc.fmt(" ({s} votes)", .{try grouped(doc, thing.num_weights)}) else "";
        try field(doc, "Weight", try doc.fmt("{d:.2} / 5 - {s}{s}", .{ game.weight, labels[index], ballots }));
    } else try field(doc, "Weight", "N/A");
    if (thing.min_age > 0) try field(doc, "Age", try doc.fmt("{d}+", .{thing.min_age}));
    if (thing.owned > 0) try field(doc, "Owned", try grouped(doc, thing.owned));
    if (thing.num_comments > 0) try field(doc, "Comments", try grouped(doc, thing.num_comments));
    try list(doc, "Designer", thing.designers, width);
    try list(doc, "Artist", thing.artists, width);
    try list(doc, "Categories", thing.categories, width);
    try list(doc, "Mechanics", thing.mechanics, width);
    try doc.add(.{ .label = "Description" });
    const description = if (thing.description.len == 0) "No description available." else try plain(doc.allocator(), thing.description);
    try doc.wrap(description, width);
}

fn range(doc: *Document, min: u32, max: u32) ![]const u8 {
    return if (min == max or min == 0) doc.fmt("{d}", .{max}) else doc.fmt("{d}-{d}", .{ min, max });
}
fn field(doc: *Document, label: []const u8, value: []const u8) !void {
    if (value.len > 0) try doc.add(.{ .label = label, .text = value, .col = value_col });
}
fn list(doc: *Document, label: []const u8, items: []const []const u8, width: u16) !void {
    var row: []const u8 = "";
    var first = true;
    for (items) |item| {
        const joined = if (row.len > 0) try doc.fmt("{s}, {s}", .{ row, item }) else item;
        if (row.len > 0 and chasen.text.displayWidth(joined) > width -| value_col) {
            try field(doc, if (first) label else "", row);
            first = false;
            row = item;
        } else row = joined;
    }
    try field(doc, if (first) label else "", row);
}
fn grouped(doc: *Document, n: u32) ![]const u8 {
    const plain_digits = try doc.fmt("{d}", .{n});
    const result = try doc.allocator().alloc(u8, plain_digits.len + (plain_digits.len - 1) / 3);
    var pos: usize = 0;
    for (plain_digits, 0..) |digit, i| {
        if (i > 0 and (plain_digits.len - i) % 3 == 0) {
            result[pos] = ',';
            pos += 1;
        }
        result[pos] = digit;
        pos += 1;
    }
    return result;
}
fn pollTable(doc: *Document, poll: bgg.Poll) !void {
    try doc.add(.{ .text = "╭────┬─────────────┬─────────────┬─────────────┬────────╮" });
    try doc.add(.{ .text = "│    │        Best │         Rec │     Not Rec │        │" });
    try doc.add(.{ .text = "│────┼─────────────┼─────────────┼─────────────┼────────│" });
    for (poll.rows) |row| {
        const total = @as(u64, row.best) + row.recommended + row.not_recommended;
        const marker: []const u8 = if (row.best > row.recommended and row.best > row.not_recommended) "★ Best" else if (@as(u64, row.best) + row.recommended > row.not_recommended) "★     " else "      ";
        try doc.add(.{ .text = try doc.fmt("│ {s:>2} │ {s:>11} │ {s:>11} │ {s:>11} │ {s} │", .{
            row.players, try votes(doc, row.best, total), try votes(doc, row.recommended, total), try votes(doc, row.not_recommended, total), marker,
        }) });
    }
    try doc.add(.{ .text = "╰────┴─────────────┴─────────────┴─────────────┴────────╯" });
}
fn votes(doc: *Document, n: u32, total: u64) ![]const u8 {
    return doc.fmt("{s} ({d}%)", .{ try grouped(doc, n), @as(u64, n) * 100 / @max(total, 1) });
}
