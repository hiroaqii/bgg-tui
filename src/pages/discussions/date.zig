//! BGG serves RFC 2822 and ISO dates. Retain the original local date when
//! displaying it, as the date shown on a forum need not be the UTC date.
const std = @import("std");

const Date = struct {
    year: u16,
    month: u8,
    day: u8,
    hour: u8 = 0,
    minute: u8 = 0,

    fn parse(raw: []const u8) ?Date {
        return parseFields(raw) catch null;
    }

    fn parseFields(raw: []const u8) !Date {
        var result: Date = undefined;
        var time: []const u8 = "";
        if (raw.len >= 10 and raw[4] == '-' and raw[7] == '-') {
            result = .{
                .year = try std.fmt.parseInt(u16, raw[0..4], 10),
                .month = try std.fmt.parseInt(u8, raw[5..7], 10),
                .day = try std.fmt.parseInt(u8, raw[8..10], 10),
            };
            if (raw.len > 11) time = raw[11..];
        } else {
            const names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
            var it = std.mem.tokenizeScalar(u8, raw, ' ');
            var day = it.next() orelse return error.Invalid;
            if (day[day.len - 1] == ',') day = it.next() orelse return error.Invalid;
            const name = it.next() orelse return error.Invalid;
            const month: u8 = for (names, 1..) |m, i| {
                if (std.ascii.eqlIgnoreCase(m, name)) break @intCast(i);
            } else return error.Invalid;
            result = .{ .year = try std.fmt.parseInt(u16, it.next() orelse return error.Invalid, 10), .month = month, .day = try std.fmt.parseInt(u8, day, 10) };
            time = it.next() orelse "";
        }
        if (result.month == 0 or result.month > 12 or result.day == 0 or result.day > std.time.epoch.getDaysInMonth(result.year, @fromBackingInt(@intCast(result.month)))) return error.Invalid;
        if (time.len >= 5 and time[2] == ':') {
            result.hour = try std.fmt.parseInt(u8, time[0..2], 10);
            result.minute = try std.fmt.parseInt(u8, time[3..5], 10);
        }
        return result;
    }

    // Gregorian calendar days measured from 1970-01-01.
    fn epochDay(self: Date) i64 {
        var year: i64 = self.year;
        if (self.month <= 2) year -= 1;
        const era = @divFloor(year, 400);
        const y = year - era * 400;
        const m = @as(i64, self.month) + @as(i64, if (self.month > 2) -3 else 9);
        return era * 146097 + y * 365 + @divTrunc(y, 4) - @divTrunc(y, 100) + @divTrunc(153 * m + 2, 5) + self.day - 719469;
    }
};

pub fn order(raw: []const u8, include_time: bool) i64 {
    const d = Date.parse(raw) orelse return std.math.minInt(i64);
    return d.epochDay() * 1440 + if (include_time) @as(i64, d.hour) * 60 + d.minute else 0;
}

pub fn render(a: std.mem.Allocator, raw: []const u8, style: []const u8, today: i64) ![]const u8 {
    const d = Date.parse(raw) orelse return raw;
    if (std.mem.eql(u8, style, "relative")) {
        const days = today - d.epochDay();
        return switch (days) {
            0 => "today",
            1 => "yesterday",
            else => if (days > 0) std.fmt.allocPrint(a, "{d} days ago", .{days}) else std.fmt.allocPrint(a, "in {d} days", .{-days}),
        };
    }
    if (std.mem.eql(u8, style, "MM/DD/YYYY") or std.mem.eql(u8, style, "DD/MM/YYYY")) {
        const month_first = style[0] == 'M';
        return std.fmt.allocPrint(a, "{d:0>2}/{d:0>2}/{d:0>4} {d:0>2}:{d:0>2}", .{
            if (month_first) d.month else d.day, if (month_first) d.day else d.month, d.year, d.hour, d.minute,
        });
    }
    const sep: u8 = if (std.mem.eql(u8, style, "yyyy/mm/dd")) '/' else '-';
    return std.fmt.allocPrint(a, "{d:0>4}{c}{d:0>2}{c}{d:0>2}", .{ d.year, sep, d.month, sep, d.day });
}

test "display local RFC and ISO dates, preserve unknown dates and support both legacy orders" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rfc = "Wed, 07 Feb 2024 20:30:00 -0800";
    try std.testing.expectEqualStrings("2024-02-07", try render(a, rfc, "yyyy-mm-dd", 0));
    try std.testing.expectEqualStrings("07/02/2024 20:30", try render(a, rfc, "DD/MM/YYYY", 0));
    try std.testing.expectEqualStrings("02/07/2024 20:30", try render(a, rfc, "MM/DD/YYYY", 0));
    try std.testing.expectEqualStrings("yesterday", try render(a, "1970-01-01", "relative", 1));
    try std.testing.expectEqualStrings("TBD", try render(a, "TBD", "yyyy/mm/dd", 0));
    try std.testing.expect(order(rfc, true) > order("2024-02-07T18:15:00Z", true));
}
