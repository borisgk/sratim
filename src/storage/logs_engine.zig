const std = @import("std");
const schema = @import("schema.zig");
pub const logs_wal = @import("logs_wal.zig");
pub const core = @import("core/mod.zig");

pub const WalOpcode = logs_wal.WalOpcode;
pub const SnapshotData = logs_wal.SnapshotData;

pub const LogsStorage = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: []const u8,
    wal_path: []const u8,
    rwlock: std.Io.RwLock = .init,

    playback_progress: std.StringHashMap(schema.PlaybackProgress),
    episode_playback_progress: std.StringHashMap(schema.EpisodePlaybackProgress),
    watch_time_buckets: std.StringHashMap(schema.WatchTimeBucket),
    login_logs: core.Stream(schema.LoginLog),

    next_playback_log_id: i64 = 1,
    next_episode_log_id: i64 = 1,
    next_login_log_id: i64 = 1,

    uncompacted_wal_records: usize = 0,
    snapshot_load_failed: bool = false,

    pub fn writeLock(self: *LogsStorage) void {
        self.rwlock.lockUncancelable(self.io);
    }
    pub fn writeUnlock(self: *LogsStorage) void {
        self.rwlock.unlock(self.io);
    }
    pub fn readLock(self: *LogsStorage) void {
        self.rwlock.lockSharedUncancelable(self.io);
    }
    pub fn readUnlock(self: *LogsStorage) void {
        self.rwlock.unlockShared(self.io);
    }

    pub fn now(self: *const LogsStorage) i64 {
        return std.Io.Timestamp.now(self.io, .real).toSeconds();
    }

    pub fn init(allocator: std.mem.Allocator, io: std.Io, file_path: []const u8, wal_path: []const u8) LogsStorage {
        return .{
            .allocator = allocator,
            .io = io,
            .file_path = file_path,
            .wal_path = wal_path,
            .uncompacted_wal_records = 0,
            .playback_progress = std.StringHashMap(schema.PlaybackProgress).init(allocator),
            .episode_playback_progress = std.StringHashMap(schema.EpisodePlaybackProgress).init(allocator),
            .watch_time_buckets = std.StringHashMap(schema.WatchTimeBucket).init(allocator),
            .login_logs = core.Stream(schema.LoginLog).init(allocator, 10_000),
        };
    }

    fn freeMemory(self: *LogsStorage) void {
        var pp_iter = self.playback_progress.iterator();
        while (pp_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.playback_progress.deinit();

        var epp_iter = self.episode_playback_progress.iterator();
        while (epp_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.episode_playback_progress.deinit();

        var wtb_iter = self.watch_time_buckets.iterator();
        while (wtb_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.watch_time_buckets.deinit();

        self.login_logs.deinit();
    }

    pub fn deinit(self: *LogsStorage) void {
        self.writeLock();
        defer self.writeUnlock();

        if (self.uncompacted_wal_records > 0 and !self.snapshot_load_failed) {
            self.snapshotLocked() catch {};
        }
        self.freeMemory();
    }

    pub fn deinitWithoutSnapshot(self: *LogsStorage) void {
        self.writeLock();
        defer self.writeUnlock();
        self.freeMemory();
    }

    // WAL & Snapshot delegation
    pub const snapshotLocked = logs_wal.snapshotLocked;
    pub const snapshot = logs_wal.snapshot;
    pub const writeWalRecord = logs_wal.writeWalRecord;
    pub const writeWalSavePlaybackProgress = logs_wal.writeWalSavePlaybackProgress;
    pub const writeWalSaveEpisodePlaybackProgress = logs_wal.writeWalSaveEpisodePlaybackProgress;
    pub const writeWalDeletePlaybackProgress = logs_wal.writeWalDeletePlaybackProgress;
    pub const writeWalDeleteEpisodePlaybackProgress = logs_wal.writeWalDeleteEpisodePlaybackProgress;
    pub const writeWalLogPlaybackEvent = logs_wal.writeWalLogPlaybackEvent;
    pub const writeWalLogEpisodePlaybackEvent = logs_wal.writeWalLogEpisodePlaybackEvent;
    pub const writeWalRecordWatchBucket = logs_wal.writeWalRecordWatchBucket;
    pub const writeWalLogLoginAttempt = logs_wal.writeWalLogLoginAttempt;
    pub const writeWalClearFailedLogins = logs_wal.writeWalClearFailedLogins;
    pub const applyWalPayload = logs_wal.applyWalPayload;
    pub const replayWal = logs_wal.replayWal;
    pub const loadSnapshot = logs_wal.loadSnapshot;
    pub const load = logs_wal.load;

    // =========================================================================
    // Login Logs Operations
    // =========================================================================

    pub fn logLoginAttempt(self: *LogsStorage, username: []const u8, status: []const u8, ip_address: []const u8) !void {
        self.writeLock();
        defer self.writeUnlock();

        const id = self.next_login_log_id;
        self.next_login_log_id += 1;

        const log = schema.LoginLog{
            .id = id,
            .username = try self.allocator.dupe(u8, username),
            .status = try self.allocator.dupe(u8, status),
            .ip_address = try self.allocator.dupe(u8, ip_address),
            .timestamp = self.now(),
        };
        try self.login_logs.appendOwned(log);
        self.writeWalLogLoginAttempt(id, username, status, ip_address, log.timestamp);
    }

    pub fn getFailedLoginAttempts(self: *LogsStorage, username: []const u8, window_seconds: i64) usize {
        self.readLock();
        defer self.readUnlock();

        const threshold = self.now() - window_seconds;
        var count: usize = 0;
        for (self.login_logs.items) |ll| {
            if (ll.timestamp >= threshold and std.mem.eql(u8, ll.username, username) and std.mem.eql(u8, ll.status, "failed")) {
                count += 1;
            }
        }
        return count;
    }

    pub fn clearFailedLogins(self: *LogsStorage, username: []const u8) void {
        self.writeLock();
        defer self.writeUnlock();

        var i: usize = 0;
        while (i < self.login_logs.items.len) {
            const ll = &self.login_logs.mutableSlice()[i];
            if (std.mem.eql(u8, ll.username, username) and std.mem.eql(u8, ll.status, "failed")) {
                var removed = self.login_logs.orderedRemove(i);
                removed.deinit(self.allocator);
            } else {
                i += 1;
            }
        }
        self.writeWalClearFailedLogins(username);
    }

    // =========================================================================
    // Movie Playback Progress & Logs
    // =========================================================================

    pub fn recordWatchBucketLocked(
        self: *LogsStorage,
        username: []const u8,
        media_type: schema.WatchMediaType,
        item_id: i64,
        hour_epoch: i64,
        seconds_delta: u64,
        plays_delta: u64,
        timestamp: i64,
    ) !void {
        const type_char: u8 = if (media_type == .movie) 'm' else 'e';
        var key_buf: [300]u8 = undefined;
        if (std.fmt.bufPrint(&key_buf, "{s}:{c}:{d}:{d}", .{ username, type_char, item_id, hour_epoch })) |stack_key| {
            if (self.watch_time_buckets.getPtr(stack_key)) |ptr| {
                ptr.seconds_watched += seconds_delta;
                ptr.play_count += plays_delta;
                if (timestamp > ptr.last_timestamp) ptr.last_timestamp = timestamp;
                return;
            }
        } else |_| {}

        const key = try std.fmt.allocPrint(self.allocator, "{s}:{c}:{d}:{d}", .{ username, type_char, item_id, hour_epoch });
        if (self.watch_time_buckets.getPtr(key)) |ptr| {
            ptr.seconds_watched += seconds_delta;
            ptr.play_count += plays_delta;
            if (timestamp > ptr.last_timestamp) ptr.last_timestamp = timestamp;
            self.allocator.free(key);
            return;
        }

        const bucket = schema.WatchTimeBucket{
            .username = try self.allocator.dupe(u8, username),
            .media_type = media_type,
            .item_id = item_id,
            .hour_epoch = hour_epoch,
            .seconds_watched = seconds_delta,
            .play_count = plays_delta,
            .last_timestamp = timestamp,
        };
        try self.watch_time_buckets.put(key, bucket);
    }

    pub fn logPlaybackEvent(self: *LogsStorage, username: []const u8, movie_id: i64, event_type: []const u8, position: f64) !void {
        _ = position;
        const seconds_delta: u64 = if (std.mem.eql(u8, event_type, "progress") or std.mem.eql(u8, event_type, "timeupdate")) 10 else 0;
        const plays_delta: u64 = if (std.mem.eql(u8, event_type, "start")) 1 else 0;
        if (seconds_delta == 0 and plays_delta == 0) return;

        self.writeLock();
        defer self.writeUnlock();

        const ts = self.now();
        const hour_epoch = @divFloor(ts, 3600);
        try self.recordWatchBucketLocked(username, .movie, movie_id, hour_epoch, seconds_delta, plays_delta, ts);
        self.writeWalRecordWatchBucket(username, .movie, movie_id, hour_epoch, seconds_delta, plays_delta, ts);
    }

    pub fn savePlaybackProgress(self: *LogsStorage, username: []const u8, movie_id: i64, position: f64, duration: f64) !void {
        self.writeLock();
        defer self.writeUnlock();

        const current_time = self.now();
        const key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, movie_id });

        if (self.playback_progress.getPtr(key)) |ptr| {
            ptr.position = position;
            ptr.duration = duration;
            ptr.updated_at = current_time;
            self.allocator.free(key);
        } else {
            const pp = schema.PlaybackProgress{
                .username = try self.allocator.dupe(u8, username),
                .movie_id = movie_id,
                .position = position,
                .duration = duration,
                .updated_at = current_time,
            };
            try self.playback_progress.put(key, pp);
        }
        self.writeWalSavePlaybackProgress(username, movie_id, position, duration, current_time);
    }

    pub fn getPlaybackProgress(self: *LogsStorage, username: []const u8, movie_id: i64) f64 {
        self.readLock();
        defer self.readUnlock();

        var key_buf: [256]u8 = undefined;
        var heap_key: ?[]u8 = null;
        defer if (heap_key) |hk| self.allocator.free(hk);

        const key = std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ username, movie_id }) catch blk: {
            heap_key = std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, movie_id }) catch return 0.0;
            break :blk heap_key.?;
        };
        if (self.playback_progress.get(key)) |pp| {
            return pp.position;
        }
        return 0.0;
    }

    pub fn getProgressForUser(self: *LogsStorage, allocator: std.mem.Allocator, username: []const u8) ![]schema.PlaybackProgress {
        self.readLock();
        defer self.readUnlock();

        var list = std.ArrayList(schema.PlaybackProgress).empty;
        errdefer {
            for (list.items) |*p| p.deinit(allocator);
            list.deinit(allocator);
        }

        var it = self.playback_progress.iterator();
        while (it.next()) |e| {
            if (std.mem.eql(u8, e.value_ptr.username, username)) {
                try list.append(allocator, try e.value_ptr.clone(allocator));
            }
        }
        return try list.toOwnedSlice(allocator);
    }

    pub fn deletePlaybackProgress(self: *LogsStorage, username: []const u8, movie_id: i64) void {
        self.writeLock();
        defer self.writeUnlock();

        var key_buf: [256]u8 = undefined;
        var heap_key: ?[]u8 = null;
        defer if (heap_key) |hk| self.allocator.free(hk);

        const key = std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ username, movie_id }) catch blk: {
            heap_key = std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, movie_id }) catch return;
            break :blk heap_key.?;
        };
        if (self.playback_progress.fetchRemove(key)) |kv| {
            self.allocator.free(kv.key);
            var val = kv.value;
            val.deinit(self.allocator);
        }
        self.writeWalDeletePlaybackProgress(username, movie_id);
    }

    // =========================================================================
    // Episode Playback Progress & Logs
    // =========================================================================

    pub fn logEpisodePlaybackEvent(self: *LogsStorage, username: []const u8, episode_id: i64, event_type: []const u8, position: f64) !void {
        _ = position;
        const seconds_delta: u64 = if (std.mem.eql(u8, event_type, "progress") or std.mem.eql(u8, event_type, "timeupdate")) 10 else 0;
        const plays_delta: u64 = if (std.mem.eql(u8, event_type, "start")) 1 else 0;
        if (seconds_delta == 0 and plays_delta == 0) return;

        self.writeLock();
        defer self.writeUnlock();

        const ts = self.now();
        const hour_epoch = @divFloor(ts, 3600);
        try self.recordWatchBucketLocked(username, .episode, episode_id, hour_epoch, seconds_delta, plays_delta, ts);
        self.writeWalRecordWatchBucket(username, .episode, episode_id, hour_epoch, seconds_delta, plays_delta, ts);
    }

    pub fn saveEpisodePlaybackProgress(self: *LogsStorage, username: []const u8, episode_id: i64, position: f64, duration: f64) !void {
        self.writeLock();
        defer self.writeUnlock();

        const current_time = self.now();
        const key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, episode_id });

        if (self.episode_playback_progress.getPtr(key)) |ptr| {
            ptr.position = position;
            ptr.duration = duration;
            ptr.updated_at = current_time;
            self.allocator.free(key);
        } else {
            const epp = schema.EpisodePlaybackProgress{
                .username = try self.allocator.dupe(u8, username),
                .episode_id = episode_id,
                .position = position,
                .duration = duration,
                .updated_at = current_time,
            };
            try self.episode_playback_progress.put(key, epp);
        }
        self.writeWalSaveEpisodePlaybackProgress(username, episode_id, position, duration, current_time);
    }

    pub fn getEpisodePlaybackProgress(self: *LogsStorage, username: []const u8, episode_id: i64) f64 {
        self.readLock();
        defer self.readUnlock();

        var key_buf: [256]u8 = undefined;
        var heap_key: ?[]u8 = null;
        defer if (heap_key) |hk| self.allocator.free(hk);

        const key = std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ username, episode_id }) catch blk: {
            heap_key = std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, episode_id }) catch return 0.0;
            break :blk heap_key.?;
        };
        if (self.episode_playback_progress.get(key)) |epp| {
            return epp.position;
        }
        return 0.0;
    }

    pub fn getEpisodeProgressForUser(self: *LogsStorage, allocator: std.mem.Allocator, username: []const u8) ![]schema.EpisodePlaybackProgress {
        self.readLock();
        defer self.readUnlock();

        var list = std.ArrayList(schema.EpisodePlaybackProgress).empty;
        errdefer {
            for (list.items) |*p| p.deinit(allocator);
            list.deinit(allocator);
        }

        var it = self.episode_playback_progress.iterator();
        while (it.next()) |e| {
            if (std.mem.eql(u8, e.value_ptr.username, username)) {
                try list.append(allocator, try e.value_ptr.clone(allocator));
            }
        }
        return try list.toOwnedSlice(allocator);
    }

    pub fn deleteEpisodePlaybackProgress(self: *LogsStorage, username: []const u8, episode_id: i64) void {
        self.writeLock();
        defer self.writeUnlock();

        var key_buf: [256]u8 = undefined;
        var heap_key: ?[]u8 = null;
        defer if (heap_key) |hk| self.allocator.free(hk);

        const key = std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ username, episode_id }) catch blk: {
            heap_key = std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, episode_id }) catch return;
            break :blk heap_key.?;
        };
        if (self.episode_playback_progress.fetchRemove(key)) |kv| {
            self.allocator.free(kv.key);
            var val = kv.value;
            val.deinit(self.allocator);
        }
        self.writeWalDeleteEpisodePlaybackProgress(username, episode_id);
    }

    // =========================================================================
    // Recently Watched
    // =========================================================================

    pub const RecentlyWatchedItem = struct {
        media_type: enum { movie, episode },
        item_id: i64,
        position: f64,
        duration: f64,
        updated_at: i64,
    };

    pub fn getRecentlyWatched(self: *LogsStorage, allocator: std.mem.Allocator, username: []const u8, limit: usize) ![]RecentlyWatchedItem {
        self.readLock();
        defer self.readUnlock();

        var list = std.ArrayList(RecentlyWatchedItem).empty;
        errdefer list.deinit(allocator);

        var m_it = self.playback_progress.iterator();
        while (m_it.next()) |e| {
            if (std.mem.eql(u8, e.value_ptr.username, username)) {
                // Must be in-progress (e.g. > 10s and not completed)
                if (e.value_ptr.position > 10.0 and (e.value_ptr.duration <= 0 or e.value_ptr.position < e.value_ptr.duration * 0.95)) {
                    try list.append(allocator, .{
                        .media_type = .movie,
                        .item_id = e.value_ptr.movie_id,
                        .position = e.value_ptr.position,
                        .duration = e.value_ptr.duration,
                        .updated_at = e.value_ptr.updated_at,
                    });
                }
            }
        }

        var ep_it = self.episode_playback_progress.iterator();
        while (ep_it.next()) |e| {
            if (std.mem.eql(u8, e.value_ptr.username, username)) {
                if (e.value_ptr.position > 10.0 and (e.value_ptr.duration <= 0 or e.value_ptr.position < e.value_ptr.duration * 0.95)) {
                    try list.append(allocator, .{
                        .media_type = .episode,
                        .item_id = e.value_ptr.episode_id,
                        .position = e.value_ptr.position,
                        .duration = e.value_ptr.duration,
                        .updated_at = e.value_ptr.updated_at,
                    });
                }
            }
        }

        std.sort.pdq(RecentlyWatchedItem, list.items, {}, struct {
            fn lessThan(_: void, a: RecentlyWatchedItem, b: RecentlyWatchedItem) bool {
                return a.updated_at > b.updated_at; // Newest first
            }
        }.lessThan);

        if (list.items.len > limit) {
            list.items.len = limit;
        }

        return try list.toOwnedSlice(allocator);
    }
};
