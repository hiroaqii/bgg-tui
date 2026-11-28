//! Values returned by the gateway live in the caller's response arena.
pub const Query = union(enum) {
    search: []const u8,
    hot,
    stats: []const u32,
    detail: u32,
    collection: []const u8,
    forums: u32,
    topics: struct { id: u32, page: u32 },
    thread: u32,
};

pub const Data = union(enum) {
    search: []const Game,
    hot: []const Game,
    stats: []const Game,
    detail: Thing,
    collection: []const Game,
    forums: []const Forum,
    topics: Topics,
    thread: Thread,
};

pub const Game = struct {
    id: u32 = 0,
    name: []const u8 = "",
    year: []const u8 = "",
    thumbnail: []const u8 = "",
    image: []const u8 = "",
    rank: u32 = 0,
    hot_rank: u32 = 0,
    plays: u32 = 0,
    rating: f64 = 0,
    geek_rating: f64 = 0,
    user_rating: f64 = 0,
    weight: f64 = 0,
    status: u8 = 0,
};

pub const Thing = struct {
    game: Game = .{},
    description: []const u8 = "",
    min_players: u32 = 0,
    max_players: u32 = 0,
    playing_time: u32 = 0,
    min_play_time: u32 = 0,
    max_play_time: u32 = 0,
    min_age: u32 = 0,
    users_rated: u32 = 0,
    owned: u32 = 0,
    num_comments: u32 = 0,
    num_weights: u32 = 0,
    stddev: f64 = 0,
    median: f64 = 0,
    designers: []const []const u8 = &.{},
    artists: []const []const u8 = &.{},
    publishers: []const []const u8 = &.{},
    categories: []const []const u8 = &.{},
    mechanics: []const []const u8 = &.{},
    poll: Poll = .{},
};
pub const Poll = struct {
    total_votes: u32 = 0,
    best_with: []const u8 = "",
    recommended_with: []const u8 = "",
    rows: []const Vote = &.{},
};
pub const Vote = struct {
    players: []const u8 = "",
    best: u32 = 0,
    recommended: u32 = 0,
    not_recommended: u32 = 0,
};

pub const Forum = struct {
    id: u32 = 0,
    title: []const u8 = "",
    description: []const u8 = "",
    num_threads: u32 = 0,
    num_posts: u32 = 0,
    last_post_date: []const u8 = "",
};
pub const Topic = struct {
    id: u32 = 0,
    subject: []const u8 = "",
    author: []const u8 = "",
    num_articles: u32 = 0,
    post_date: []const u8 = "",
    last_post_date: []const u8 = "",
};
pub const Topics = struct { items: []const Topic = &.{}, page: u32 = 1, total_pages: u32 = 1 };
pub const Thread = struct { id: u32 = 0, subject: []const u8 = "", articles: []const Article = &.{} };
pub const Article = struct { id: u32 = 0, username: []const u8 = "", post_date: []const u8 = "", body: []const u8 = "" };
