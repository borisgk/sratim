const std = @import("std");
const engine = @import("../engine.zig");
const SratimStorage = engine.SratimStorage;

pub const RecentlyAddedKind = enum {
    movie,
    show,
};

pub const RecentlyAddedItem = struct {
    kind: RecentlyAddedKind,
    id: i64,
    title: []const u8,
    poster_path: ?[]const u8,
    has_thumb: bool = false,
    badge: []const u8,
    sort_ts: i64,
    sort_id: i64,

    pub fn deinit(self: *RecentlyAddedItem, allocator: std.mem.Allocator) void {
        allocator.free(self.title);
        if (self.poster_path) |p| allocator.free(p);
        allocator.free(self.badge);
    }
};

const ShowBatchAgg = struct {
    latest_ts: i64 = 0,
    latest_id: i64 = 0,
    latest_season: i32 = 0,
    latest_episode: i32 = 0,
    batch_count: usize = 0,
    distinct_seasons: usize = 0,
    seasons_seen: [32]i32 = @splat(0),
    seasons_seen_len: usize = 0,

    fn recordSeason(self: *ShowBatchAgg, season: i32) void {
        for (self.seasons_seen[0..self.seasons_seen_len]) |s| {
            if (s == season) return;
        }
        self.distinct_seasons += 1;
        if (self.seasons_seen_len < self.seasons_seen.len) {
            self.seasons_seen[self.seasons_seen_len] = season;
            self.seasons_seen_len += 1;
        }
    }
};

/// Returns up to `limit` recently added movies and smartly-grouped TV shows.
/// - Movies from `.Movies` libraries (`include_in_dashboard == true`) appear individually with release year badge.
/// - TV episodes from `.Shows` libraries collapse to 1 card per show ordered by newest episode `added_at`
///   (falling back to `id` descending for legacy items with `added_at == 0`), with a smart badge:
///   - Single episode in latest 24h batch: `S2 E06`
///   - Multiple episodes in one season:    `Season 2`
///   - Multiple seasons in latest batch:   `3 Seasons`
pub fn getRecentlyAdded(
    self: *SratimStorage,
    allocator: std.mem.Allocator,
    limit: usize,
) ![]RecentlyAddedItem {
    if (limit == 0) return &.{};

    self.readLock();
    defer self.readUnlock();

    var items = std.ArrayList(RecentlyAddedItem).empty;
    errdefer {
        for (items.items) |*it| it.deinit(allocator);
        items.deinit(allocator);
    }

    // 1. Collect present Movies from Movies libraries included in dashboard
    var m_it = self.movies.iterator();
    while (m_it.next()) |e| {
        const m = e.value_ptr;
        if (!m.is_present) continue;
        const lib = self.libraries.get(m.library_id) orelse continue;
        if (!lib.include_in_dashboard or lib.lib_type != .Movies) continue;

        const title_src = m.title orelse m.clean_name;
        const title = try allocator.dupe(u8, title_src);
        errdefer allocator.free(title);
        const poster = if (m.poster_path) |p| try allocator.dupe(u8, p) else null;
        errdefer if (poster) |p| allocator.free(p);

        const badge_src = if (m.release_date) |rd| (if (rd.len >= 4) rd[0..4] else "") else "";
        const badge = try allocator.dupe(u8, badge_src);
        errdefer allocator.free(badge);

        try items.append(allocator, .{
            .kind = .movie,
            .id = m.id,
            .title = title,
            .poster_path = poster,
            .has_thumb = m.has_thumb,
            .badge = badge,
            .sort_ts = m.added_at,
            .sort_id = m.id,
        });
    }

    // 2. Pass 1 over present episodes: find latest added_at and latest episode id per show
    var show_aggs = std.AutoHashMap(i64, ShowBatchAgg).init(allocator);
    defer show_aggs.deinit();

    var ep_it1 = self.episodes.iterator();
    while (ep_it1.next()) |e| {
        const ep = e.value_ptr;
        if (!ep.is_present) continue;
        const sh = self.shows.get(ep.show_id) orelse continue;
        if (!sh.is_present) continue;
        const lib = self.libraries.get(sh.library_id) orelse continue;
        if (!lib.include_in_dashboard or lib.lib_type != .Shows) continue;

        const gop = try show_aggs.getOrPut(ep.show_id);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{
                .latest_ts = ep.added_at,
                .latest_id = ep.id,
                .latest_season = ep.season,
                .latest_episode = ep.episode,
            };
        } else {
            const agg = gop.value_ptr;
            const is_newer = (ep.added_at > agg.latest_ts) or
                (ep.added_at == agg.latest_ts and ep.id > agg.latest_id);
            if (is_newer) {
                agg.latest_ts = ep.added_at;
                agg.latest_id = ep.id;
                agg.latest_season = ep.season;
                agg.latest_episode = ep.episode;
            }
        }
    }

    // 3. Pass 2 over present episodes: group episodes belonging to each show's latest batch (24h window)
    const BATCH_WINDOW_SEC: i64 = 24 * 3600;
    var ep_it2 = self.episodes.iterator();
    while (ep_it2.next()) |e| {
        const ep = e.value_ptr;
        if (!ep.is_present) continue;
        const agg = show_aggs.getPtr(ep.show_id) orelse continue;
        const in_batch = if (agg.latest_ts > 0)
            (ep.added_at >= agg.latest_ts - BATCH_WINDOW_SEC)
        else
            true; // Legacy catalog (added_at == 0): treat all present episodes as one batch
        if (in_batch) {
            agg.batch_count += 1;
            agg.recordSeason(ep.season);
        }
    }

    // 4. Emit one smartly-badged card per show
    var agg_it = show_aggs.iterator();
    while (agg_it.next()) |e| {
        const show_id = e.key_ptr.*;
        const agg = e.value_ptr;
        const sh = self.shows.get(show_id) orelse continue;

        const title = try allocator.dupe(u8, sh.title);
        errdefer allocator.free(title);
        const poster = if (sh.poster_path) |p| try allocator.dupe(u8, p) else null;
        errdefer if (poster) |p| allocator.free(p);

        const badge = if (agg.batch_count <= 1)
            try std.fmt.allocPrint(allocator, "S{d} E{d:0>2}", .{ agg.latest_season, @max(0, agg.latest_episode) })
        else if (agg.distinct_seasons <= 1)
            try std.fmt.allocPrint(allocator, "Season {d}", .{agg.latest_season})
        else
            try std.fmt.allocPrint(allocator, "{d} Seasons", .{agg.distinct_seasons});
        errdefer allocator.free(badge);

        try items.append(allocator, .{
            .kind = .show,
            .id = sh.id,
            .title = title,
            .poster_path = poster,
            .has_thumb = sh.has_thumb,
            .badge = badge,
            .sort_ts = agg.latest_ts,
            .sort_id = agg.latest_id,
        });
    }

    // 5. Sort descending by added_at, then by id descending
    std.sort.pdq(RecentlyAddedItem, items.items, {}, struct {
        fn lessThan(_: void, a: RecentlyAddedItem, b: RecentlyAddedItem) bool {
            if (a.sort_ts != b.sort_ts) return a.sort_ts > b.sort_ts;
            return a.sort_id > b.sort_id;
        }
    }.lessThan);

    // 6. Truncate to `limit` and free excess entries
    if (items.items.len > limit) {
        for (items.items[limit..]) |*it| it.deinit(allocator);
        items.shrinkRetainingCapacity(limit);
    }

    return try items.toOwnedSlice(allocator);
}
