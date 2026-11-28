//! Open only the numeric BGG target selected by a page. A late launcher failure
//! belongs to that operation and must not appear over another game or thread.
const std = @import("std");
const builtin = @import("builtin");
const chasen = @import("chasen");
pub const Target = struct {
    page: enum { boardgame, thread },
    id: u32,
    generation: u64,
};
pub const Result = struct { target: Target, ok: bool };
pub fn open(comptime Msg: type, ctx: *chasen.Ctx(Msg), target: Target) !void {
    const Worker = struct {
        fn run(t: *Target, a: std.mem.Allocator, io: std.Io) std.Io.Cancelable!Msg {
            var buffer: [96]u8 = undefined;
            const url = std.fmt.bufPrint(&buffer, "https://boardgamegeek.com/{s}/{d}", .{ @tagName(t.page), t.id }) catch unreachable;
            const opener = if (builtin.os.tag == .macos) "open" else "xdg-open";
            const result = std.process.run(a, io, .{ .argv = &.{ opener, url }, .stdout_limit = .limited(8192), .stderr_limit = .limited(8192) }) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                return .{ .browser = .{ .target = t.*, .ok = false } };
            };
            defer a.free(result.stdout);
            defer a.free(result.stderr);
            return .{ .browser = .{ .target = t.*, .ok = result.term == .exited and result.term.exited == 0 } };
        }
        fn failed(t: *Target, _: chasen.TaskStartError, _: std.mem.Allocator) Msg {
            return .{ .browser = .{ .target = t.*, .ok = false } };
        }
        fn cleanup(t: *Target, a: std.mem.Allocator) void {
            a.destroy(t);
        }
    };
    const snapshot = try ctx.allocator().create(Target);
    errdefer ctx.allocator().destroy(snapshot);
    snapshot.* = target;
    _ = try ctx.task().spawnOwned(snapshot, .{ .run = Worker.run, .failed = Worker.failed, .cleanup = Worker.cleanup });
}
