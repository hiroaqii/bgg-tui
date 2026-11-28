//! The disk cache outlives pages. A terminal handle belongs to one selected
//! game and one Chasen runtime, even when two games share an image URL.
const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");
const graphics = @import("chasen_graphics_chasen");
const display = @import("../shell/display.zig");
const cache = @import("cache.zig");

pub const Candidate = struct {
    source: enum { hot, collection, detail },
    game_id: u32,
    url: []const u8,

    fn matches(self: Candidate, other: Candidate) bool {
        return self.source == other.source and self.game_id == other.game_id and std.mem.eql(u8, self.url, other.url);
    }
};

pub const Msg = union(enum) {
    downloaded: struct { generation: u64, failure: ?anyerror },
    loaded: struct { request: chasen.TerminalImageRequestId, handle: chasen.TerminalImageHandle },
    failed: struct { request: chasen.TerminalImageRequestId, reason: chasen.TerminalImageLoadError },

    /// Worker messages have no heap payload. Chasen reclaims undispatched
    /// image handles from its terminal registry on shutdown.
    pub fn deinit(_: *Msg, _: std.mem.Allocator) void {}
};

const Stage = enum { absent, empty, waiting, downloading, cached, loading, showing, failed };

const Download = struct {
    generation: u64,
    url: []const u8,
    path: []const u8,

    fn create(a: std.mem.Allocator, generation: u64, url: []const u8, path: []const u8) !*Download {
        const owned_url = try a.dupe(u8, url);
        errdefer a.free(owned_url);
        const owned_path = try a.dupe(u8, path);
        errdefer a.free(owned_path);
        const result = try a.create(Download);
        result.* = .{ .generation = generation, .url = owned_url, .path = owned_path };
        return result;
    }

    fn destroy(self: *Download, a: std.mem.Allocator) void {
        a.free(self.url);
        a.free(self.path);
        a.destroy(self);
    }
};

pub fn Controller(comptime AppMsg: type) type {
    return struct {
        const Self = @This();
        const Ctx = chasen.Ctx(AppMsg);
        const Request = struct { id: chasen.TerminalImageRequestId, generation: u64 };

        allocator: std.mem.Allocator,
        directory: ?[]const u8,
        candidate: ?Candidate = null,
        path: ?[]const u8 = null,
        generation: u64 = 0,
        stable_frames: u64 = 0,
        revealing: bool = false,
        stage: Stage = .absent,
        error_text: []const u8 = "",
        task: ?chasen.TaskId = null,
        request: ?Request = null,
        handle: ?chasen.TerminalImageHandle = null,
        retired: std.ArrayList(chasen.TerminalImageHandle) = .empty,

        pub fn init(a: std.mem.Allocator, env: ?*const std.process.Environ.Map) !Self {
            var retired: std.ArrayList(chasen.TerminalImageHandle) = .empty;
            try retired.ensureTotalCapacity(a, 2);
            errdefer retired.deinit(a);
            return .{ .allocator = a, .directory = try cache.directory(a, env), .retired = retired };
        }

        pub fn deinit(self: *Self) void {
            self.forgetCandidate();
            if (self.directory) |dir| self.allocator.free(dir);
            self.retired.deinit(self.allocator);
            self.* = undefined;
        }

        fn forgetCandidate(self: *Self) void {
            if (self.candidate) |candidate| self.allocator.free(candidate.url);
            if (self.path) |path| self.allocator.free(path);
            self.candidate = null;
            self.path = null;
        }

        pub fn sync(self: *Self, ctx: *Ctx, next: ?Candidate, revealing: bool) !void {
            self.revealing = revealing;
            if (if (self.candidate) |last| next != null and last.matches(next.?) else next == null) {
                return self.advance(ctx);
            }

            const url = if (next) |candidate| try self.allocator.dupe(u8, candidate.url) else "";
            errdefer self.allocator.free(url);
            const path = if (next != null and self.directory != null and url.len > 0)
                try cache.filePath(self.allocator, self.directory.?, url)
            else
                null;
            errdefer if (path) |value| self.allocator.free(value);

            if (self.handle) |handle| try self.retire(ctx, handle);
            self.handle = null;
            if (self.task) |id| ctx.task().requestCancel(id);
            self.task = null;
            self.forgetCandidate();
            self.generation += 1;
            self.stage = .absent;
            self.stable_frames = 0;
            self.error_text = "";
            if (next) |candidate| {
                self.candidate = .{ .game_id = candidate.game_id, .source = candidate.source, .url = url };
                self.path = path;
                if (url.len == 0) {
                    self.stage = .empty;
                } else switch (cache.format(url)) {
                    .webp => self.fail(if (candidate.source == .detail) "WebP covers not supported yet" else "WebP not supported"),
                    .unknown => self.fail(if (candidate.source == .detail) "Cover format not supported" else "Unsupported format"),
                    .png, .jpeg => {
                        if (path) |file| {
                            self.stage = if (cache.exists(ctx.io(), file)) .cached else .waiting;
                            if (candidate.source == .detail) self.stable_frames = 12;
                        } else self.fail("Image cache directory is unavailable");
                    },
                }
            }
            self.advance(ctx);
        }

        fn fail(self: *Self, label: []const u8) void {
            self.stage = .failed;
            self.error_text = label;
        }

        pub fn needsFrames(self: *const Self) bool {
            return self.retired.items.len != 0 or self.stage == .waiting or
                (self.stage == .cached and !self.revealing and self.request == null);
        }

        pub fn tick(self: *Self, ctx: *Ctx, elapsed: u64) !void {
            self.stable_frames +|= elapsed;
            self.advance(ctx);
        }

        fn advance(self: *Self, ctx: *Ctx) void {
            while (self.retired.getLastOrNull()) |handle| {
                ctx.image().unload(handle) catch break;
                _ = self.retired.pop();
            }
            if (self.stage == .waiting and self.stable_frames >= 12) {
                const capture = Download.create(self.allocator, self.generation, self.candidate.?.url, self.path.?) catch {
                    self.fail("Could not start image cache task");
                    return;
                };
                self.task = ctx.task().spawnOwned(capture, .{ .run = run, .failed = startFailed, .cleanup = Download.destroy }) catch {
                    capture.destroy(self.allocator);
                    self.fail("Could not start image cache task");
                    return;
                };
                self.stage = .downloading;
            }
            if (self.stage != .cached or self.revealing or self.request != null or self.retired.items.len != 0) return;
            const id = ctx.image().loadPath(self.path.?, loaded, failed) catch |err| {
                if (err != error.TerminalImageLoadLimitExceeded) self.fail("Could not load image");
                return;
            };
            self.request = .{ .id = id, .generation = self.generation };
            self.stage = .loading;
        }

        fn run(capture: *Download, a: std.mem.Allocator, io: std.Io) std.Io.Cancelable!AppMsg {
            cache.fetch(a, io, capture.url, capture.path) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                return .{ .cover = .{ .downloaded = .{ .generation = capture.generation, .failure = err } } };
            };
            return .{ .cover = .{ .downloaded = .{ .generation = capture.generation, .failure = null } } };
        }

        fn startFailed(capture: *Download, reason: chasen.TaskStartError, _: std.mem.Allocator) AppMsg {
            return .{ .cover = .{ .downloaded = .{ .generation = capture.generation, .failure = reason } } };
        }

        fn loaded(id: chasen.TerminalImageRequestId, handle: chasen.TerminalImageHandle) AppMsg {
            return .{ .cover = .{ .loaded = .{ .request = id, .handle = handle } } };
        }

        fn failed(id: chasen.TerminalImageRequestId, reason: chasen.TerminalImageLoadError) AppMsg {
            return .{ .cover = .{ .failed = .{ .request = id, .reason = reason } } };
        }

        fn retire(self: *Self, ctx: *Ctx, handle: chasen.TerminalImageHandle) !void {
            ctx.image().unload(handle) catch try self.retired.append(self.allocator, handle);
        }

        fn finishRequest(self: *Self, id: chasen.TerminalImageRequestId) bool {
            const request = self.request orelse return false;
            if (request.id.id != id.id) return false;
            self.request = null;
            return request.generation == self.generation and self.stage == .loading;
        }

        pub fn update(self: *Self, msg: Msg, ctx: *Ctx) !void {
            switch (msg) {
                .downloaded => |result| {
                    if (result.generation != self.generation or self.stage != .downloading) return;
                    self.task = null;
                    if (result.failure) |err| self.fail(switch (err) {
                        error.ImageTooLarge => "Image too large",
                        error.InvalidImage, error.UnsupportedFormat => "Could not load image",
                        else => "ImageRequestFailed",
                    }) else self.stage = .cached;
                },
                .loaded => |result| {
                    if (self.finishRequest(result.request)) {
                        self.handle = result.handle;
                        self.stage = .showing;
                    } else try self.retire(ctx, result.handle);
                },
                .failed => |result| {
                    if (self.finishRequest(result.request)) {
                        // The adapter could read the header but could not decode
                        // or transmit this file. A later visit may fetch it anew.
                        if (result.reason == .load_failed) {
                            if (self.path) |file| std.Io.Dir.cwd().deleteFile(ctx.io(), file) catch {};
                        }
                        self.fail(switch (result.reason) {
                            .unsupported => "Images unsupported",
                            .load_failed => "Could not load image",
                            .registry_full => "Image registry full",
                        });
                    }
                },
            }
            self.advance(ctx);
        }

        pub fn view(self: *const Self, area: *chasen.Surface, p: display.Palette, border: []const u8, title: []const u8) !void {
            area.clearAll();
            const panel = ui.Panel.frame(area, .{ .title = title, .border = display.borderFor(border), .border_style = p.border, .title_style = p.title });
            panel.view();
            var content = panel.contentSurface();
            content.clearAll();
            if (!self.revealing and self.handle != null) {
                const handle = self.handle.?;
                content.drawTerminalImage(handle, graphics.coverArtTerminalImageOptions()) catch {
                    ui.message_block.drawCenteredText(&content, content.size().height / 2, "Could not draw image", p.subtle);
                };
                return;
            }
            const label = switch (self.stage) {
                .absent, .empty => "No cover image",
                .failed => self.error_text,
                else => "Loading cover...",
            };
            ui.message_block.drawCenteredText(&content, content.size().height / 2, label, p.subtle);
        }
    };
}

test {
    _ = @import("cache.zig");
    _ = @import("owner_test.zig");
}
