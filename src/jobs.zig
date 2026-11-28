//! BGG workers own their inputs until Chasen joins them. Each successful reply
//! carries a separate arena that can move directly into a page.
const std = @import("std");
const chasen = @import("chasen");
const bgg = @import("bgg/root.zig");

pub const Kind = std.meta.Tag(bgg.Query);

pub const Reply = struct {
    generation: u64,
    kind: Kind,
    data: ?bgg.Data = null,
    failure: ?anyerror = null,
    arena: std.heap.ArenaAllocator,

    pub fn failed(allocator: std.mem.Allocator, kind: Kind, generation: u64, reason: anyerror) Reply {
        return .{ .generation = generation, .kind = kind, .failure = reason, .arena = .init(allocator) };
    }

    pub fn deinit(self: *Reply) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

const Capture = struct {
    arena: std.heap.ArenaAllocator,
    token: []const u8,
    query: bgg.Query,
    generation: u64,

    fn init(gpa: std.mem.Allocator, token: []const u8, query: bgg.Query, generation: u64) !*Capture {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const owned: bgg.Query = switch (query) {
            .search => |s| .{ .search = try a.dupe(u8, s) },
            .collection => |s| .{ .collection = try a.dupe(u8, s) },
            .stats => |ids| .{ .stats = try a.dupe(u32, ids) },
            else => query,
        };
        const credential = try a.dupe(u8, token);
        const self = try gpa.create(Capture);
        self.* = .{ .arena = arena, .query = owned, .token = credential, .generation = generation };
        return self;
    }

    fn cleanup(self: *Capture, gpa: std.mem.Allocator) void {
        self.arena.deinit();
        gpa.destroy(self);
    }
};

/// Only the most recent request of each kind can be relevant. Pages still
/// compare generations when receiving a completion that preceded cancellation.
pub fn Tasks(comptime Msg: type) type {
    return struct {
        const Self = @This();
        active: std.EnumArray(Kind, ?Active) = .initFill(null),
        const Active = struct { id: chasen.TaskId, generation: u64 };

        pub fn start(self: *Self, ctx: *chasen.Ctx(Msg), token: []const u8, query: bgg.Query, generation: u64) !void {
            self.cancel(ctx, query);
            const capture = try Capture.init(ctx.allocator(), token, query, generation);
            errdefer capture.cleanup(ctx.allocator());
            const id = try ctx.task().spawnOwned(capture, .{ .run = run, .failed = failed, .cleanup = Capture.cleanup });
            self.active.set(query, .{ .id = id, .generation = generation });
        }

        fn run(capture: *Capture, allocator: std.mem.Allocator, io: std.Io) std.Io.Cancelable!Msg {
            var arena: std.heap.ArenaAllocator = .init(allocator);
            const data = bgg.fetch(arena.allocator(), io, capture.token, capture.query) catch |err| {
                arena.deinit();
                if (err == error.Canceled) return error.Canceled;
                return .{ .reply = Reply.failed(allocator, capture.query, capture.generation, err) };
            };
            return .{ .reply = .{ .generation = capture.generation, .kind = capture.query, .data = data, .arena = arena } };
        }

        fn failed(capture: *Capture, reason: chasen.TaskStartError, allocator: std.mem.Allocator) Msg {
            return .{ .reply = Reply.failed(allocator, capture.query, capture.generation, reason) };
        }

        pub fn finish(self: *Self, reply: *const Reply) void {
            if (self.active.get(reply.kind)) |active| {
                if (active.generation == reply.generation) self.active.set(reply.kind, null);
            }
        }

        pub fn cancel(self: *Self, ctx: *chasen.Ctx(Msg), kind: Kind) void {
            if (self.active.get(kind)) |active| ctx.task().requestCancel(active.id);
            self.active.set(kind, null);
        }
    };
}

test "queued search owns user input and credential separately from the page" {
    const a = std.testing.allocator;
    var query = [_]u8{ 'a', 'b', 'c' };
    var token = [_]u8{ 'x', 'y' };
    const capture = try Capture.init(a, &token, .{ .search = &query }, 4);
    defer capture.cleanup(a);
    token[0] = 'z';
    query[2] = 'd';
    try std.testing.expectEqualStrings("xy", capture.token);
    try std.testing.expectEqualStrings("abc", capture.query.search);
}
