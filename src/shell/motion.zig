//! Frame numbers are supplied by the shell. Both the settings preview and a
//! screen reveal paint the same deterministic transition on a clipped surface.
const std = @import("std");
const chasen = @import("chasen");
const anim = chasen.anim;
const Kind = anim.TransitionKind;
const edge: chasen.Color = .{ .rgb = .{ 0x4e, 0xcd, 0xc4 } };
const glitch_glyphs = [_][]const u8{ "@", "#", "$", "%", "&", "*", "!", "?", "+", "=", "~", "^", "x", "X", "░", "▒", "▓", "█" };
const rain_glyphs = [_][]const u8{ "0", "1", "3", "7", "9", "A", "B", "C", "D", "E", "F", "$", "#", "@", "%", "&", "+", "=", "░", "▒", "▓" };
const Selection = enum { none, invert, wave, blink, glitch, scan };
const mix_step: u64 = 0x9e3779b97f4a7c15;

pub const State = struct {
    transition: anim.Transition = .{},

    pub fn start(self: *State, name: []const u8, seed: u64) void {
        const kind: Kind = if (std.mem.eql(u8, name, "random")) result: {
            var rng = std.Random.SplitMix64.init(seed);
            const kinds = std.enums.values(Kind);
            break :result kinds[1 + rng.next() % (kinds.len - 1)];
        } else if (std.mem.eql(u8, name, "lines-cross")) .lines_cross else if (std.mem.eql(u8, name, "code-rain")) .code_rain else std.meta.stringToEnum(Kind, name) orelse .none;
        self.transition = .init(kind, switch (kind) {
            .none => 0,
            .glitch => 180,
            .dissolve => 60,
            .fade, .sweep, .code_rain, .shutter, .iris, .lines, .lines_cross, .spiral, .scanline, .warp => 72,
        });
    }

    pub fn active(self: State) bool {
        return !self.transition.done();
    }

    pub fn step(self: *State) void {
        if (self.active()) _ = self.transition.step();
    }

    pub fn loopFrame(self: *State, elapsed: u64) void {
        if (self.transition.max_frame != 0) self.transition.frame = 1 + elapsed % self.transition.max_frame;
    }

    pub fn draw(self: State, surface: *chasen.Surface) void {
        const size = surface.size();
        if (!self.active() or size.width == 0 or size.height == 0) return;
        const p = self.transition.progress();
        switch (self.transition.kind) {
            .none => {},
            .shutter, .sweep, .scanline => drawWipe(surface, self.transition.kind, p),
            .warp, .lines, .lines_cross => drawMovingRows(surface, self.transition.kind, p),
            else => for (0..size.height) |y| {
                for (0..size.width) |x| {
                    const pos: chasen.Position = .{ .col = @intCast(x), .row = @intCast(y) };
                    const cell = surface.readCell(pos) orelse continue;
                    if (cell.isBlank() and self.transition.kind != .iris) continue;
                    const changed = self.transform(cell, pos.col, pos.row, p, size);
                    if (!cell.eql(changed)) surface.writeCellBorrowed(pos, changed);
                }
            },
        }
    }

    fn transform(self: State, input: chasen.Cell, col: u16, row: u16, p: f32, size: chasen.Size) chasen.Cell {
        var cell = input;
        if (self.transition.kind == .fade) {
            cell.style = .{ .fg = .{ .index = @intFromFloat(232 + 23 * p) } };
            return cell;
        }
        if (cell.char.width != 1 and self.transition.kind != .iris) return cell;
        switch (self.transition.kind) {
            .glitch => {
                const tick = self.transition.frame / 5;
                const last = 1 - p;
                const squared = last * last;
                const fourth = squared * squared;
                if (noise(tick, row, col) % 1000 < @as(u16, @intFromFloat(400 * fourth * fourth))) {
                    cell.char.grapheme = glitch_glyphs[noise(tick + 17, row, col) % glitch_glyphs.len];
                    cell.style = .{ .fg = edge };
                }
            },
            .code_rain => {
                const jitter = f(noise(23, row, col) % 100) * 0.0028;
                if (p >= @min(0.96, 0.22 + f(row) / f(size.height) * 0.48 + jitter)) return cell;
                const head = p * (f(size.height) + 10) - 5 + f(noise(self.transition.frame / 8, 0, col) % 7);
                const distance = head - f(row);
                if (distance < 0 or distance > 6) return .blank;
                cell.char.grapheme = rain_glyphs[noise(self.transition.frame / 5 + 41, row, col) % rain_glyphs.len];
                cell.style = if (distance <= 1) .{ .fg = .{ .rgb = .{ 216, 255, 216 } }, .bold = true } else .{ .fg = .{ .rgb = .{ 0, 215, 95 } } };
            },
            .dissolve => {
                const threshold = (row * @as(u32, 7919) + col * @as(u32, 6271)) % 1000 + 1;
                if (p < f(threshold) / 1001) return .blank;
            },
            .spiral, .iris => {
                const half_w = f(size.width - 1) / 2;
                const half_h = f(size.height - 1) / 2;
                const dx = (f(col) - half_w) / @max(1, half_w);
                const dy = (f(row) - half_h) / @max(1, half_h);
                const radius = @sqrt((dx * dx + dy * dy) / 2);
                if (self.transition.kind == .iris) return if (radius > p) .blank else cell;
                const angle = (std.math.atan2(dy, dx) + std.math.pi) / (2 * std.math.pi);
                const threshold = @min(0.98, 0.06 + radius * 0.68 + @mod(angle + radius * 1.35, 1.0) * 0.26);
                if (threshold > p) return .blank;
                if (p - threshold < 0.035) cell.style = .{ .fg = edge, .bold = true };
            },
            else => unreachable,
        }
        return cell;
    }
};

fn f(number: anytype) f32 {
    return @floatFromInt(number);
}

fn noise(tick: u64, row: u16, col: u16) u64 {
    const position = @as(u64, row) * 4099 + col;
    var generator = std.Random.SplitMix64.init((tick ^ (position *% mix_step)) -% mix_step);
    return generator.next();
}

fn smooth(p: f32) f32 {
    return p * p * (3 - 2 * p);
}

fn drawWipe(area: *chasen.Surface, kind: Kind, p: f32) void {
    const size = area.size();
    switch (kind) {
        .sweep => {
            const x: u16 = @intFromFloat(anim.ease.outQuad(p) * f(size.width));
            if (x >= size.width) return;
            area.clear(.{ .col = x, .row = 0, .width = size.width - x, .height = size.height });
            if (x > 0) for (0..size.height) |y| {
                _ = area.borrowTextAt(.{ .col = x, .row = @intCast(y) }, "▌", .{ .fg = edge });
            };
        },
        .scanline => {
            const y: u16 = @intFromFloat(p * (f(size.height) + 1));
            if (y >= size.height) return;
            area.clear(.{ .col = 0, .row = y + 1, .width = size.width, .height = size.height - y - 1 });
            for (0..size.width) |i| {
                const x: u16 = @intCast(i);
                const pos: chasen.Position = .{ .col = x, .row = y };
                var cell = area.readCell(pos) orelse continue;
                if (cell.isBlank()) continue;
                cell.style = .{ .fg = edge, .bold = true };
                area.writeCellBorrowed(pos, cell);
            }
        },
        .shutter => {
            const visible: u16 = @intFromFloat(@ceil(smooth(p) * f(size.height)));
            const top = (size.height - visible) / 2;
            const bottom = top + visible;
            area.clear(.{ .col = 0, .row = 0, .width = size.width, .height = top });
            area.clear(.{ .col = 0, .row = bottom, .width = size.width, .height = size.height - bottom });
            for (0..size.width) |x| {
                if (top > 0) {
                    _ = area.borrowTextAt(
                        .{ .col = @intCast(x), .row = top - 1 },
                        "─",
                        .{ .fg = edge },
                    );
                }
                if (bottom < size.height) {
                    _ = area.borrowTextAt(
                        .{ .col = @intCast(x), .row = bottom },
                        "─",
                        .{ .fg = edge },
                    );
                }
            }
        },
        else => unreachable,
    }
}

fn drawMovingRows(area: *chasen.Surface, kind: Kind, p: f32) void {
    const size = area.size();
    for (0..size.height) |i| {
        const row: u16 = @intCast(i);
        if (kind == .warp) {
            const amplitude = @floor(6 * (1 - smooth(p)));
            const offset = @round(@sin(f(row) * 0.72 + p * 8) * amplitude);
            shift(area, row, size.width, @intFromFloat(offset), true);
        } else {
            var width = size.width;
            while (width > 0) : (width -= 1) {
                const cell = area.readCell(.{ .col = width - 1, .row = row }) orelse continue;
                if (!cell.isBlank()) break;
            }
            const delay = f(row) / f(size.height) * 0.6;
            const portion = anim.ease.outQuad((p - delay) / 0.4);
            const offset: i32 = if (kind == .lines_cross and row % 2 == 1)
                -@as(i32, width) + @as(i32, @intFromFloat(f(width) * portion))
            else
                @intFromFloat(f(width) * (1 - portion));
            shift(area, row, width, offset, false);
        }
    }
}

/// Traverse from the far edge, so the destination never destroys an unread
/// source cell. Wide graphemes are drawn by the next normal frame.
fn shift(area: *chasen.Surface, row: u16, width: u16, offset: i32, clear_spaces: bool) void {
    if (offset == 0) return;
    for (0..width) |i| {
        const dst: u16 = @intCast(if (offset > 0) width - i - 1 else i);
        const src = @as(i32, dst) - offset;
        const original = if (src >= 0 and src < width) area.readCell(.{ .col = @intCast(src), .row = row }) else null;
        const cell = original orelse chasen.Cell.blank;
        area.writeCellBorrowed(
            .{ .col = dst, .row = row },
            if (cell.char.width != 1 or (clear_spaces and cell.isBlank())) .blank else cell,
        );
    }
}

pub fn selectionNeedsFrames(name: []const u8) bool {
    return switch (std.meta.stringToEnum(Selection, name) orelse .none) {
        .none, .invert => false,
        .wave, .blink, .scan, .glitch => true,
    };
}

pub fn focus(surface: *chasen.Surface, col: u16, row: u16, text: []const u8, base: chasen.TextStyle, name: []const u8, frame: u64) void {
    const effect = std.meta.stringToEnum(Selection, name) orelse .none;
    var style = base;
    switch (effect) {
        .invert => {
            style.bold = true;
            style.reverse = true;
        },
        .blink => if (!anim.blink.isOn(frame, 90, 0.5)) {
            style = .{};
        },
        else => {},
    }
    if (effect == .none or effect == .blink or effect == .invert) {
        _ = surface.borrowTextAt(.{ .col = col, .row = row }, text, style);
        return;
    }
    const wave_colors = [_][3]u8{ .{ 255, 107, 107 }, .{ 255, 230, 109 }, .{ 78, 205, 196 }, .{ 69, 183, 209 }, .{ 150, 206, 180 } };
    const scan_colors = [_][3]u8{ .{ 248, 248, 242 }, wave_colors[2], wave_colors[3] };
    var count: usize = 0;
    if (effect == .scan) {
        var graphemes = chasen.text.graphemeIterator(text);
        while (graphemes.next() != null) count += 1;
    }
    const scan = (frame / 3) % (count + scan_colors.len + 3);
    var x = col;
    var index: usize = 0;
    var graphemes = chasen.text.graphemeIterator(text);
    while (graphemes.next()) |grapheme| : (index += 1) {
        if (x >= surface.size().width) break;
        const original = grapheme.bytes(text);
        const width = chasen.text.displayWidth(original);
        var bytes = original;
        style = base;
        switch (effect) {
            .wave => {
                const phase: f64 = @as(f64, @floatFromInt(frame)) * 0.05 - @as(f64, @floatFromInt(index)) * 0.3;
                const color: usize = @intFromFloat((@sin(phase) + 1) * 2);
                style.fg = .{ .rgb = wave_colors[color] };
                style.bold = true;
            },
            .scan => if (index <= scan and scan - index < scan_colors.len) {
                style.fg = .{ .rgb = scan_colors[scan - index] };
                style.bold = true;
            },
            .glitch => {
                style.bold = true;
                const tick = frame / 4;
                if (width == 1 and original[0] != ' ' and noise(tick, 0, @intCast(index)) % 100 < 8)
                    bytes = glitch_glyphs[noise(tick + 17, 0, @intCast(index)) % glitch_glyphs.len];
            },
            else => unreachable,
        }
        _ = surface.borrowTextAt(.{ .col = x, .row = row }, bytes, style);
        x +|= width;
    }
}

test "scanline reveals successive rows and ceases to change completed frames" {
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(16, 4);
    defer terminal.deinit();
    var animation: State = .{};
    animation.start("scanline", 10);
    const last_frame = animation.transition.max_frame;
    for ([_]u64{ 0, last_frame / 2, last_frame }, [_]u16{ 0, 2, 3 }) |frame, visible| {
        animation.transition.frame = frame;
        for (0..4) |y| {
            _ = terminal.surface.borrowTextAt(
                .{ .col = 0, .row = @intCast(y) },
                "Game",
                .{},
            );
        }
        animation.draw(&terminal.surface);
        try terminal.expectCellText(.{ .col = 0, .row = visible }, "G");
        if (visible < 3) try terminal.expectCellText(.{ .col = 0, .row = visible + 1 }, " ");
        if (frame < last_frame) {
            const cell = terminal.surface.readCell(.{ .col = 0, .row = visible }).?;
            try std.testing.expect(cell.style.bold);
        }
    }
    try std.testing.expect(!animation.active());
}

test "all configured transitions accept a small surface and finish without altering final content" {
    const config = @import("../config.zig");
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(24, 7);
    defer terminal.deinit();
    for (config.choices(.transition)) |name| {
        var animation: State = .{};
        animation.start(name, 42);
        try std.testing.expectEqual(!std.mem.eql(u8, name, "none"), animation.active());
        for (0..animation.transition.max_frame + 1) |_| {
            _ = terminal.surface.borrowTextAt(.{ .col = 0, .row = 0 }, "港湾 Game", .{});
            animation.draw(&terminal.surface);
            animation.step();
        }
        try terminal.expectCellText(.{ .col = 0, .row = 0 }, "港");
        try terminal.expectCellText(.{ .col = 5, .row = 0 }, "G");
    }
}

test "sweep edge and unrevealed styled spaces match the terminal transitions" {
    var terminal: chasen.testing.TestSurface = undefined;
    try terminal.init(12, 3);
    defer terminal.deinit();
    var animation: State = .{};
    animation.start("sweep", 0);
    animation.transition.frame = animation.transition.max_frame / 2;
    animation.draw(&terminal.surface);
    try terminal.expectCellText(.{ .col = 9, .row = 0 }, "▌");

    _ = terminal.surface.borrowTextAt(.{ .col = 3, .row = 1 }, " ", .{ .reverse = true });
    animation.start("warp", 0);
    animation.draw(&terminal.surface);
    try std.testing.expect(!terminal.surface.readCell(.{ .col = 7, .row = 1 }).?.style.reverse);
    _ = terminal.surface.borrowTextAt(.{ .col = 0, .row = 0 }, " ", .{ .reverse = true });
    animation.start("iris", 0);
    animation.draw(&terminal.surface);
    try std.testing.expect(!terminal.surface.readCell(.{ .col = 0, .row = 0 }).?.style.reverse);
}
