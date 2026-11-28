//! Drill-down from a game's forums to a page of topics and then one thread.
//! Returning a level retains that level's selection and invalidates the
//! pending request for the abandoned child.
const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");
const bgg = @import("../bgg/types.zig");
const config = @import("../config.zig");
const jobs = @import("../jobs.zig");
const display = @import("../shell/display.zig");
const Thread = @import("discussions/thread.zig").Thread;
const lists = @import("discussions/lists.zig");
const date = @import("discussions/date.zig");

pub const Screen = enum { forums, topics, thread };
pub const Action = union(enum) {
    none,
    menu,
    quit,
    detail,
    request: struct { query: bgg.Query, generation: u64 },
    open_browser: struct { id: u32, generation: u64 },
};

pub const State = struct {
    allocator: std.mem.Allocator,
    screen: Screen = .forums,
    game_name: []const u8 = "",
    generation: u64 = 0,
    pending: ?jobs.Kind = null,
    forums_reply: ?jobs.Reply = null,
    topics_reply: ?jobs.Reply = null,
    thread_reply: ?jobs.Reply = null,
    forums_sorted: []const bgg.Forum = &.{},
    labels: lists.Labels = .{},
    forum_focus: ui.FocusList = .{},
    topic_focus: ui.FocusList = .{},
    thread: Thread,
    thread_id: u32 = 0,
    browser_generation: u64 = 0,
    today: i64 = 0,

    pub fn init(a: std.mem.Allocator) State {
        return .{ .allocator = a, .thread = Thread.init(a) };
    }

    pub fn deinit(self: *State) void {
        self.thread.doc.deinit();
        drop(&self.thread_reply);
        drop(&self.topics_reply);
        drop(&self.forums_reply);
        self.allocator.free(self.game_name);
    }

    pub fn open(self: *State, game: bgg.Game, io: std.Io) !Action {
        const name = try self.allocator.dupe(u8, game.name);
        self.allocator.free(self.game_name);
        self.game_name = name;
        self.thread.reset();
        drop(&self.thread_reply);
        drop(&self.topics_reply);
        drop(&self.forums_reply);
        self.forums_sorted = &.{};
        self.labels = .{};
        self.forum_focus = .{};
        self.topic_focus = .{};
        self.screen = .forums;
        self.today = @divFloor(std.Io.Timestamp.now(io, .real).toSeconds(), std.time.s_per_day);
        return self.request(.{ .forums = game.id });
    }

    fn request(self: *State, query: bgg.Query) Action {
        self.pending = query;
        self.generation += 1;
        return .{ .request = .{ .generation = self.generation, .query = query } };
    }

    fn requestPage(self: *State, page: u32) Action {
        const forum = self.selectedForum() orelse return .none;
        self.screen = .topics;
        self.topic_focus = .{};
        drop(&self.topics_reply);
        return self.request(.{ .topics = .{ .id = forum.id, .page = page } });
    }

    fn selectedForum(self: *const State) ?bgg.Forum {
        if (self.forums_sorted.len == 0) return null;
        return self.forums_sorted[self.forum_focus.focused()];
    }
    fn topics(self: *const State) ?bgg.Topics {
        const reply = self.topics_reply orelse return null;
        return (reply.data orelse return null).topics;
    }
    fn articleList(self: *const State) ?bgg.Thread {
        const reply = self.thread_reply orelse return null;
        return (reply.data orelse return null).thread;
    }
    pub fn browserFailed(self: *State, id: u32, generation: u64) void {
        if (self.screen == .thread and self.thread_id == id and self.browser_generation == generation)
            self.thread.open_failed = true;
    }

    pub fn accept(self: *State, incoming: jobs.Reply, store: *const config.Store) !bool {
        var reply = incoming;
        if (self.generation != reply.generation or self.pending != reply.kind) {
            reply.deinit();
            return false;
        }
        errdefer reply.deinit();
        switch (reply.kind) {
            .forums => {
                if (reply.data) |data| {
                    const sorted = try reply.arena.allocator().dupe(bgg.Forum, data.forums);
                    std.mem.sort(bgg.Forum, sorted, {}, activeFirst);
                    self.labels = try lists.Labels.init(reply.arena.allocator(), sorted, store.date_format, self.today);
                    self.forums_sorted = sorted;
                    self.forum_focus = .init(sorted.len);
                }
                self.forums_reply = reply;
            },
            .topics => {
                if (reply.data) |data| self.topic_focus = .init(data.topics.items.len);
                self.topics_reply = reply;
            },
            .thread => {
                if (reply.data) |data| try self.thread.build(data.thread, store, self.today);
                self.thread_reply = reply;
            },
            else => unreachable,
        }
        self.pending = null;
        return true;
    }

    pub fn resize(self: *State, dimensions: chasen.Size, store: *const config.Store) !void {
        self.thread.dimensions = dimensions;
        if (self.articleList()) |t| try self.thread.build(t, store, self.today);
    }
    pub fn title(self: *const State) []const u8 {
        return if (self.screen == .thread) "thread" else "forums";
    }
    pub fn event(self: *State, ev: chasen.Event, store: *const config.Store) !Action {
        if (ev != .key_press) return .none;
        const key = ev.key_press;
        if (key.matches('q', .{})) return .quit;
        if (key.matches('m', .{}) or key.matches(chasen.Key.escape, .{})) return .menu;
        if (key.matches('b', .{})) {
            self.pending = null;
            switch (self.screen) {
                .forums => return .detail,
                .topics => {
                    self.screen = .forums;
                    self.topic_focus = .{};
                    drop(&self.topics_reply);
                },
                .thread => {
                    self.screen = .topics;
                    self.browser_generation += 1;
                    self.thread.reset();
                    drop(&self.thread_reply);
                },
            }
            return .none;
        }
        switch (self.screen) {
            .forums => {
                if (key.matches(chasen.Key.enter, .{})) return self.requestPage(1);
                move(&self.forum_focus, key);
            },
            .topics => {
                const page = self.topics() orelse return .none;
                if (key.matches('n', .{}) and page.page < page.total_pages) return self.requestPage(page.page + 1);
                if (key.matches('p', .{}) and page.page > 1) return self.requestPage(page.page - 1);
                if (key.matches(chasen.Key.enter, .{}) and page.items.len > 0) {
                    self.thread_id = page.items[self.topic_focus.focused()].id;
                    self.browser_generation += 1;
                    self.screen = .thread;
                    return self.request(.{ .thread = self.thread_id });
                }
                move(&self.topic_focus, key);
            },
            .thread => {
                const t = self.articleList() orelse return .none;
                if (key.matches('o', .{})) {
                    self.thread.open_failed = false;
                    self.browser_generation += 1;
                    return .{ .open_browser = .{ .id = self.thread_id, .generation = self.browser_generation } };
                }
                if (key.matches('s', .{})) {
                    self.thread.newest = !self.thread.newest;
                    try self.thread.build(t, store, self.today);
                    self.thread.offset = 0;
                } else self.thread.scroll(key, store);
            },
        }
        return .none;
    }

    pub fn view(self: *const State, body: *chasen.Surface, p: display.Palette, store: *const config.Store, frame: u64) !void {
        switch (self.screen) {
            .forums => try lists.forums(body, p, self.game_name, self.labels, self.forum_focus.focused(), self.forums_reply != null and self.forums_reply.?.data != null, failure(self.forums_reply), store.selection, frame),
            .topics => try lists.topics(body, p, if (self.selectedForum()) |forum| forum.title else "Forum", self.topics(), self.topic_focus.focused(), failure(self.topics_reply), store.date_format, self.today, store.selection, frame),
            .thread => try self.thread.view(body, p, store, self.articleList(), failure(self.thread_reply), self.thread_id),
        }
    }
};

fn drop(slot: *?jobs.Reply) void {
    if (slot.*) |*owned| owned.deinit();
    slot.* = null;
}
fn failure(reply: ?jobs.Reply) ?anyerror {
    return if (reply) |r| r.failure else null;
}
fn activeFirst(_: void, left: bgg.Forum, right: bgg.Forum) bool {
    return date.order(left.last_post_date, true) > date.order(right.last_post_date, true);
}
fn move(focus: *ui.FocusList, key: chasen.Key) void {
    if (key.matches('j', .{}) or key.matches(chasen.Key.down, .{})) focus.moveNext();
    if (key.matches('k', .{}) or key.matches(chasen.Key.up, .{})) focus.movePrev();
}

test "late topic page cannot replace its parent after b, and paging remains bounded" {
    const a = std.testing.allocator;
    var page = State.init(a);
    defer page.deinit();
    const store = config.Store.defaults(a);
    const first = (try page.open(.{ .id = 13, .name = "CATAN" }, std.testing.io)).request;
    const forums_data = [_]bgg.Forum{ .{ .id = 100, .last_post_date = "2020-01-01" }, .{ .id = 101, .last_post_date = "2023-01-01" } };
    const dummy = struct {
        fn success(generation: u64, data: bgg.Data) jobs.Reply {
            return .{ .arena = .init(std.testing.allocator), .kind = @fromBackingInt(@intCast(@backingInt(data))), .generation = generation, .data = data };
        }
    };
    _ = try page.accept(dummy.success(first.generation, .{ .forums = &forums_data }), &store);
    const enter: chasen.Event = .{ .key_press = .{ .codepoint = chasen.Key.enter } };
    const next = (try page.event(enter, &store)).request;
    try std.testing.expectEqual(@as(u32, 101), next.query.topics.id);
    _ = try page.accept(dummy.success(next.generation, .{ .topics = .{ .page = 1, .total_pages = 2 } }), &store);
    try std.testing.expectEqual(Action.none, try page.event(.{ .key_press = .{ .codepoint = 'p' } }, &store));
    const second = (try page.event(.{ .key_press = .{ .codepoint = 'n' } }, &store)).request;
    try std.testing.expectEqual(@as(u32, 2), second.query.topics.page);
    _ = try page.event(.{ .key_press = .{ .codepoint = 'b' } }, &store);
    try std.testing.expect(!(try page.accept(dummy.success(second.generation, .{ .topics = .{} }), &store)));
    try std.testing.expectEqual(Screen.forums, page.screen);
    try std.testing.expectEqual(@as(u32, 101), page.selectedForum().?.id);
}

test {
    _ = @import("discussions/fixtures_test.zig");
}
