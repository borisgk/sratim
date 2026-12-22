const std = @import("std");
const schema = @import("schema.zig");
const logs_engine = @import("logs_engine.zig");
const snapshot_mod = @import("snapshot.zig");
const LogsStorage = logs_engine.LogsStorage;

pub const WalOpcode = enum(u8) {
    save_playback_progress = 1,
    save_episode_playback_progress = 2,
    delete_playback_progress = 3,
    delete_episode_playback_progress = 4,
    log_playback_event = 5,
    log_episode_playback_event = 6,
    log_login_attempt = 7,
    clear_failed_logins = 8,
    record_watch_bucket = 9,
    _,
};

pub const SnapshotData = struct {
    version: u32 = 1,
    next_playback_log_id: i64 = 1,
    next_episode_log_id: i64 = 1,
    next_login_log_id: i64 = 1,
    playback_progress: []const schema.PlaybackProgress = &.{},
    episode_playback_progress: []const schema.EpisodePlaybackProgress = &.{},
    watch_time_buckets: []const schema.WatchTimeBucket = &.{},
    // Legacy v1 fields read only for automatic migration into watch_time_buckets:
    playback_logs: []const schema.PlaybackLog = &.{},
    episode_playback_logs: []const schema.EpisodePlaybackLog = &.{},
    login_logs: []const schema.LoginLog = &.{},
};

pub const SnapshotWriteData = struct {
    version: u32 = 2,
    next_playback_log_id: i64 = 1,
    next_episode_log_id: i64 = 1,
    next_login_log_id: i64 = 1,
    playback_progress: []const schema.PlaybackProgress = &.{},
    episode_playback_progress: []const schema.EpisodePlaybackProgress = &.{},
    watch_time_buckets: []const schema.WatchTimeBucket = &.{},
    login_logs: []const schema.LoginLog = &.{},
};

pub fn snapshotLocked(self: *LogsStorage) !void {
    if (self.snapshot_load_failed) return error.SnapshotLoadFailed;

    var pp_list = std.ArrayList(schema.PlaybackProgress).empty;
    defer pp_list.deinit(self.allocator);
    var pp_it = self.playback_progress.iterator();
    while (pp_it.next()) |e| try pp_list.append(self.allocator, e.value_ptr.*);

    var epp_list = std.ArrayList(schema.EpisodePlaybackProgress).empty;
    defer epp_list.deinit(self.allocator);
    var epp_it = self.episode_playback_progress.iterator();
    while (epp_it.next()) |e| try epp_list.append(self.allocator, e.value_ptr.*);

    var wtb_list = std.ArrayList(schema.WatchTimeBucket).empty;
    defer wtb_list.deinit(self.allocator);
    var wtb_it = self.watch_time_buckets.iterator();
    while (wtb_it.next()) |e| try wtb_list.append(self.allocator, e.value_ptr.*);

    const snap = SnapshotWriteData{
        .version = 2,
        .next_playback_log_id = self.next_playback_log_id,
        .next_episode_log_id = self.next_episode_log_id,
        .next_login_log_id = self.next_login_log_id,
        .playback_progress = pp_list.items,
        .episode_playback_progress = epp_list.items,
        .watch_time_buckets = wtb_list.items,
        .login_logs = self.login_logs.items,
    };

    const json_str = try std.json.Stringify.valueAlloc(self.allocator, snap, .{ .whitespace = .minified });
    defer self.allocator.free(json_str);

    try snapshot_mod.saveAtomicDurable(self.allocator, self.io, self.file_path, json_str);

    // Reset WAL file since all state is snapshotted
    const wal_file = std.Io.Dir.cwd().createFile(self.io, self.wal_path, .{}) catch return;
    wal_file.close(self.io);
    self.uncompacted_wal_records = 0;
}

pub fn snapshot(self: *LogsStorage) !void {
    self.writeLock();
    defer self.writeUnlock();
    try self.snapshotLocked();
}

pub fn writeWalRecord(self: *LogsStorage, payload: []const u8) void {
    const magic = "WAL1";
    const payload_len: u32 = @intCast(payload.len);
    const crc = std.hash.Crc32.hash(payload);

    var header: [12]u8 = undefined;
    @memcpy(header[0..4], magic);
    std.mem.writeInt(u32, header[4..8], payload_len, .little);
    std.mem.writeInt(u32, header[8..12], crc, .little);

    const file = std.Io.Dir.cwd().createFile(self.io, self.wal_path, .{
        .truncate = false,
    }) catch |err| {
        std.debug.print("LogsStorage: failed to open WAL file {s}: {}\n", .{ self.wal_path, err });
        return;
    };
    defer file.close(self.io);

    const offset = file.length(self.io) catch 0;
    var frame_buf: [512]u8 = undefined;
    const total_len = 12 + payload.len;
    if (total_len <= frame_buf.len) {
        @memcpy(frame_buf[0..12], &header);
        @memcpy(frame_buf[12..total_len], payload);
        file.writePositionalAll(self.io, frame_buf[0..total_len], offset) catch return;
    } else {
        file.writePositionalAll(self.io, &header, offset) catch return;
        file.writePositionalAll(self.io, payload, offset + 12) catch return;
    }
    file.sync(self.io) catch {};

    self.uncompacted_wal_records += 1;
    if (!self.snapshot_load_failed and (self.uncompacted_wal_records >= 200 or offset + total_len >= 512 * 1024)) {
        self.snapshotLocked() catch {};
    }
}

/// Truncates `s` to at most `max_bytes` without splitting a multi-byte UTF-8 codepoint.
pub fn truncateUtf8(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0xC0) == 0x80) {
        end -= 1;
    }
    return s[0..end];
}

pub fn writeWalRecordWatchBucket(
    self: *LogsStorage,
    username: []const u8,
    media_type: schema.WatchMediaType,
    item_id: i64,
    hour_epoch: i64,
    seconds_delta: u64,
    plays_delta: u64,
    timestamp: i64,
) void {
    var buf: [280]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.record_watch_bucket);
    pos += 1;
    buf[pos] = if (media_type == .movie) 0 else 1;
    pos += 1;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], item_id, .little);
    pos += 8;
    std.mem.writeInt(i64, buf[pos..][0..8], hour_epoch, .little);
    pos += 8;
    std.mem.writeInt(u64, buf[pos..][0..8], seconds_delta, .little);
    pos += 8;
    std.mem.writeInt(u64, buf[pos..][0..8], plays_delta, .little);
    pos += 8;
    std.mem.writeInt(i64, buf[pos..][0..8], timestamp, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalSavePlaybackProgress(self: *LogsStorage, username: []const u8, movie_id: i64, position: f64, duration: f64, updated_at: i64) void {
    var buf: [256]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.save_playback_progress);
    pos += 1;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], movie_id, .little);
    pos += 8;
    std.mem.writeInt(u64, buf[pos..][0..8], @as(u64, @bitCast(position)), .little);
    pos += 8;
    std.mem.writeInt(u64, buf[pos..][0..8], @as(u64, @bitCast(duration)), .little);
    pos += 8;
    std.mem.writeInt(i64, buf[pos..][0..8], updated_at, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalSaveEpisodePlaybackProgress(self: *LogsStorage, username: []const u8, episode_id: i64, position: f64, duration: f64, updated_at: i64) void {
    var buf: [256]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.save_episode_playback_progress);
    pos += 1;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], episode_id, .little);
    pos += 8;
    std.mem.writeInt(u64, buf[pos..][0..8], @as(u64, @bitCast(position)), .little);
    pos += 8;
    std.mem.writeInt(u64, buf[pos..][0..8], @as(u64, @bitCast(duration)), .little);
    pos += 8;
    std.mem.writeInt(i64, buf[pos..][0..8], updated_at, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalDeletePlaybackProgress(self: *LogsStorage, username: []const u8, movie_id: i64) void {
    var buf: [256]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.delete_playback_progress);
    pos += 1;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], movie_id, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalDeleteEpisodePlaybackProgress(self: *LogsStorage, username: []const u8, episode_id: i64) void {
    var buf: [256]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.delete_episode_playback_progress);
    pos += 1;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], episode_id, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalLogPlaybackEvent(self: *LogsStorage, id: i64, username: []const u8, movie_id: i64, event_type: []const u8, position: f64, timestamp: i64) void {
    var buf: [512]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    const ev_slice = truncateUtf8(event_type, 100);
    const ev_len: u16 = @intCast(ev_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.log_playback_event);
    pos += 1;
    std.mem.writeInt(i64, buf[pos..][0..8], id, .little);
    pos += 8;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], movie_id, .little);
    pos += 8;
    std.mem.writeInt(u16, buf[pos..][0..2], ev_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + ev_len], ev_slice);
    pos += ev_len;
    std.mem.writeInt(u64, buf[pos..][0..8], @as(u64, @bitCast(position)), .little);
    pos += 8;
    std.mem.writeInt(i64, buf[pos..][0..8], timestamp, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalLogEpisodePlaybackEvent(self: *LogsStorage, id: i64, username: []const u8, episode_id: i64, event_type: []const u8, position: f64, timestamp: i64) void {
    var buf: [512]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    const ev_slice = truncateUtf8(event_type, 100);
    const ev_len: u16 = @intCast(ev_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.log_episode_playback_event);
    pos += 1;
    std.mem.writeInt(i64, buf[pos..][0..8], id, .little);
    pos += 8;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(i64, buf[pos..][0..8], episode_id, .little);
    pos += 8;
    std.mem.writeInt(u16, buf[pos..][0..2], ev_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + ev_len], ev_slice);
    pos += ev_len;
    std.mem.writeInt(u64, buf[pos..][0..8], @as(u64, @bitCast(position)), .little);
    pos += 8;
    std.mem.writeInt(i64, buf[pos..][0..8], timestamp, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalLogLoginAttempt(self: *LogsStorage, id: i64, username: []const u8, status: []const u8, ip_address: []const u8, timestamp: i64) void {
    var buf: [512]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    const st_slice = truncateUtf8(status, 50);
    const st_len: u16 = @intCast(st_slice.len);
    const ip_slice = truncateUtf8(ip_address, 100);
    const ip_len: u16 = @intCast(ip_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.log_login_attempt);
    pos += 1;
    std.mem.writeInt(i64, buf[pos..][0..8], id, .little);
    pos += 8;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    std.mem.writeInt(u16, buf[pos..][0..2], st_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + st_len], st_slice);
    pos += st_len;
    std.mem.writeInt(u16, buf[pos..][0..2], ip_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + ip_len], ip_slice);
    pos += ip_len;
    std.mem.writeInt(i64, buf[pos..][0..8], timestamp, .little);
    pos += 8;
    self.writeWalRecord(buf[0..pos]);
}

pub fn writeWalClearFailedLogins(self: *LogsStorage, username: []const u8) void {
    var buf: [256]u8 = undefined;
    const u_slice = truncateUtf8(username, 200);
    const u_len: u16 = @intCast(u_slice.len);
    var pos: usize = 0;
    buf[pos] = @backingInt(WalOpcode.clear_failed_logins);
    pos += 1;
    std.mem.writeInt(u16, buf[pos..][0..2], u_len, .little);
    pos += 2;
    @memcpy(buf[pos .. pos + u_len], u_slice);
    pos += u_len;
    self.writeWalRecord(buf[0..pos]);
}

pub fn applyWalPayload(self: *LogsStorage, payload: []const u8) !void {
    if (payload.len < 1) return;
    const raw_op = payload[0];
    const op: WalOpcode = @fromBackingInt(@intCast(raw_op));
    switch (op) {
        .save_playback_progress => {
            if (payload.len < 3) return;
            const u_len = std.mem.readInt(u16, payload[1..3], .little);
            if (payload.len < 3 + u_len + 32) return;
            const username = payload[3 .. 3 + u_len];
            var pos: usize = 3 + u_len;
            const movie_id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const position: f64 = @bitCast(std.mem.readInt(u64, payload[pos..][0..8], .little));
            pos += 8;
            const duration: f64 = @bitCast(std.mem.readInt(u64, payload[pos..][0..8], .little));
            pos += 8;
            const updated_at = std.mem.readInt(i64, payload[pos..][0..8], .little);

            const key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, movie_id });
            if (self.playback_progress.getPtr(key)) |ptr| {
                ptr.position = position;
                ptr.duration = duration;
                ptr.updated_at = updated_at;
                self.allocator.free(key);
            } else {
                const pp = schema.PlaybackProgress{
                    .username = try self.allocator.dupe(u8, username),
                    .movie_id = movie_id,
                    .position = position,
                    .duration = duration,
                    .updated_at = updated_at,
                };
                try self.playback_progress.put(key, pp);
            }
        },
        .save_episode_playback_progress => {
            if (payload.len < 3) return;
            const u_len = std.mem.readInt(u16, payload[1..3], .little);
            if (payload.len < 3 + u_len + 32) return;
            const username = payload[3 .. 3 + u_len];
            var pos: usize = 3 + u_len;
            const episode_id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const position: f64 = @bitCast(std.mem.readInt(u64, payload[pos..][0..8], .little));
            pos += 8;
            const duration: f64 = @bitCast(std.mem.readInt(u64, payload[pos..][0..8], .little));
            pos += 8;
            const updated_at = std.mem.readInt(i64, payload[pos..][0..8], .little);

            const key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, episode_id });
            if (self.episode_playback_progress.getPtr(key)) |ptr| {
                ptr.position = position;
                ptr.duration = duration;
                ptr.updated_at = updated_at;
                self.allocator.free(key);
            } else {
                const epp = schema.EpisodePlaybackProgress{
                    .username = try self.allocator.dupe(u8, username),
                    .episode_id = episode_id,
                    .position = position,
                    .duration = duration,
                    .updated_at = updated_at,
                };
                try self.episode_playback_progress.put(key, epp);
            }
        },
        .delete_playback_progress => {
            if (payload.len < 3) return;
            const u_len = std.mem.readInt(u16, payload[1..3], .little);
            if (payload.len < 3 + u_len + 8) return;
            const username = payload[3 .. 3 + u_len];
            const movie_id = std.mem.readInt(i64, payload[3 + u_len ..][0..8], .little);

            var key_buf: [256]u8 = undefined;
            var heap_key: ?[]u8 = null;
            defer if (heap_key) |hk| self.allocator.free(hk);
            const key = std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ username, movie_id }) catch blk: {
                heap_key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, movie_id });
                break :blk heap_key.?;
            };
            if (self.playback_progress.fetchRemove(key)) |kv| {
                self.allocator.free(kv.key);
                var val = kv.value;
                val.deinit(self.allocator);
            }
        },
        .delete_episode_playback_progress => {
            if (payload.len < 3) return;
            const u_len = std.mem.readInt(u16, payload[1..3], .little);
            if (payload.len < 3 + u_len + 8) return;
            const username = payload[3 .. 3 + u_len];
            const episode_id = std.mem.readInt(i64, payload[3 + u_len ..][0..8], .little);

            var key_buf: [256]u8 = undefined;
            var heap_key: ?[]u8 = null;
            defer if (heap_key) |hk| self.allocator.free(hk);
            const key = std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ username, episode_id }) catch blk: {
                heap_key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ username, episode_id });
                break :blk heap_key.?;
            };
            if (self.episode_playback_progress.fetchRemove(key)) |kv| {
                self.allocator.free(kv.key);
                var val = kv.value;
                val.deinit(self.allocator);
            }
        },
        .log_playback_event => {
            if (payload.len < 1 + 8 + 2) return;
            var pos: usize = 1;
            const id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const u_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + u_len + 8 + 2 > payload.len) return;
            const username = payload[pos .. pos + u_len];
            pos += u_len;
            const movie_id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const ev_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + ev_len + 16 > payload.len) return;
            const event_type = payload[pos .. pos + ev_len];
            pos += ev_len;
            const position: f64 = @bitCast(std.mem.readInt(u64, payload[pos..][0..8], .little));
            pos += 8;
            const timestamp = std.mem.readInt(i64, payload[pos..][0..8], .little);

            if (id >= self.next_playback_log_id) self.next_playback_log_id = id + 1;
            _ = position;
            const seconds_delta: u64 = if (std.mem.eql(u8, event_type, "progress") or std.mem.eql(u8, event_type, "timeupdate")) 10 else 0;
            const plays_delta: u64 = if (std.mem.eql(u8, event_type, "start")) 1 else 0;
            if (seconds_delta > 0 or plays_delta > 0) {
                try self.recordWatchBucketLocked(username, .movie, movie_id, @divFloor(timestamp, 3600), seconds_delta, plays_delta, timestamp);
            }
        },
        .log_episode_playback_event => {
            if (payload.len < 1 + 8 + 2) return;
            var pos: usize = 1;
            const id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const u_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + u_len + 8 + 2 > payload.len) return;
            const username = payload[pos .. pos + u_len];
            pos += u_len;
            const episode_id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const ev_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + ev_len + 16 > payload.len) return;
            const event_type = payload[pos .. pos + ev_len];
            pos += ev_len;
            const position: f64 = @bitCast(std.mem.readInt(u64, payload[pos..][0..8], .little));
            pos += 8;
            const timestamp = std.mem.readInt(i64, payload[pos..][0..8], .little);

            if (id >= self.next_episode_log_id) self.next_episode_log_id = id + 1;
            _ = position;
            const seconds_delta: u64 = if (std.mem.eql(u8, event_type, "progress") or std.mem.eql(u8, event_type, "timeupdate")) 10 else 0;
            const plays_delta: u64 = if (std.mem.eql(u8, event_type, "start")) 1 else 0;
            if (seconds_delta > 0 or plays_delta > 0) {
                try self.recordWatchBucketLocked(username, .episode, episode_id, @divFloor(timestamp, 3600), seconds_delta, plays_delta, timestamp);
            }
        },
        .record_watch_bucket => {
            if (payload.len < 4) return;
            const media_type: schema.WatchMediaType = if (payload[1] == 0) .movie else .episode;
            const u_len = std.mem.readInt(u16, payload[2..4], .little);
            if (payload.len < 4 + u_len + 40) return;
            const username = payload[4 .. 4 + u_len];
            var pos: usize = 4 + u_len;
            const item_id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const hour_epoch = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const seconds_delta = std.mem.readInt(u64, payload[pos..][0..8], .little);
            pos += 8;
            const plays_delta = std.mem.readInt(u64, payload[pos..][0..8], .little);
            pos += 8;
            const timestamp = std.mem.readInt(i64, payload[pos..][0..8], .little);
            try self.recordWatchBucketLocked(username, media_type, item_id, hour_epoch, seconds_delta, plays_delta, timestamp);
        },
        .log_login_attempt => {
            if (payload.len < 1 + 8 + 2) return;
            var pos: usize = 1;
            const id = std.mem.readInt(i64, payload[pos..][0..8], .little);
            pos += 8;
            const u_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + u_len + 2 > payload.len) return;
            const username = payload[pos .. pos + u_len];
            pos += u_len;
            const st_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + st_len + 2 > payload.len) return;
            const status = payload[pos .. pos + st_len];
            pos += st_len;
            const ip_len = std.mem.readInt(u16, payload[pos..][0..2], .little);
            pos += 2;
            if (pos + ip_len + 8 > payload.len) return;
            const ip_address = payload[pos .. pos + ip_len];
            pos += ip_len;
            const timestamp = std.mem.readInt(i64, payload[pos..][0..8], .little);

            if (id >= self.next_login_log_id) self.next_login_log_id = id + 1;
            const log = schema.LoginLog{
                .id = id,
                .username = try self.allocator.dupe(u8, username),
                .status = try self.allocator.dupe(u8, status),
                .ip_address = try self.allocator.dupe(u8, ip_address),
                .timestamp = timestamp,
            };
            try self.login_logs.appendOwned(log);
        },
        .clear_failed_logins => {
            if (payload.len < 3) return;
            const u_len = std.mem.readInt(u16, payload[1..3], .little);
            if (payload.len < 3 + u_len) return;
            const username = payload[3 .. 3 + u_len];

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
        },
        _ => return,
    }
}

pub fn replayWal(self: *LogsStorage) !usize {
    const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, self.wal_path, self.allocator, std.Io.Limit.limited(100 * 1024 * 1024)) catch |err| {
        if (err == error.FileNotFound) return 0;
        return err;
    };
    defer self.allocator.free(bytes);

    if (bytes.len < 12) return 0;

    var offset: usize = 0;
    var replayed_count: usize = 0;

    while (offset + 12 <= bytes.len) {
        const magic = bytes[offset..][0..4];
        if (!std.mem.eql(u8, magic, "WAL1")) {
            std.debug.print("LogsStorage: WAL magic mismatch at offset {d}, stopping replay\n", .{offset});
            break;
        }

        const payload_len = std.mem.readInt(u32, bytes[offset + 4 ..][0..4], .little);
        const expected_crc = std.mem.readInt(u32, bytes[offset + 8 ..][0..4], .little);

        if (offset + 12 + payload_len > bytes.len) {
            std.debug.print("LogsStorage: truncated WAL record at offset {d} (expected {d} bytes, remaining {d}), stopping replay\n", .{
                offset, payload_len, bytes.len - (offset + 12),
            });
            break;
        }

        const payload = bytes[offset + 12 .. offset + 12 + payload_len];
        const actual_crc = std.hash.Crc32.hash(payload);
        if (actual_crc != expected_crc) {
            std.debug.print("LogsStorage: WAL record CRC32 mismatch at offset {d}, stopping replay\n", .{offset});
            break;
        }

        try self.applyWalPayload(payload);
        replayed_count += 1;
        offset += 12 + payload_len;
    }

    return replayed_count;
}

pub fn loadSnapshot(self: *LogsStorage) !bool {
    const content = std.Io.Dir.cwd().readFileAlloc(self.io, self.file_path, self.allocator, std.Io.Limit.limited(512 * 1024 * 1024)) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    defer self.allocator.free(content);

    const trimmed = std.mem.trim(u8, content, " \t\r\n");
    if (trimmed.len == 0) return false;

    const parsed = try std.json.parseFromSlice(SnapshotData, self.allocator, trimmed, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    const val = parsed.value;
    self.next_playback_log_id = val.next_playback_log_id;
    self.next_episode_log_id = val.next_episode_log_id;
    self.next_login_log_id = val.next_login_log_id;

    for (val.playback_progress) |pp| {
        const cloned = try pp.clone(self.allocator);
        const key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ cloned.username, cloned.movie_id });
        try self.playback_progress.put(key, cloned);
    }

    for (val.episode_playback_progress) |epp| {
        const cloned = try epp.clone(self.allocator);
        const key = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ cloned.username, cloned.episode_id });
        try self.episode_playback_progress.put(key, cloned);
    }

    for (val.watch_time_buckets) |wtb| {
        try self.recordWatchBucketLocked(
            wtb.username,
            wtb.media_type,
            wtb.item_id,
            wtb.hour_epoch,
            wtb.seconds_watched,
            wtb.play_count,
            wtb.last_timestamp,
        );
    }

    // One-time migration: fold legacy v1 raw playback_logs / episode_playback_logs into watch_time_buckets
    if (val.playback_logs.len > 0 or val.episode_playback_logs.len > 0) {
        for (val.playback_logs) |pl| {
            const seconds_delta: u64 = if (std.mem.eql(u8, pl.event_type, "progress") or std.mem.eql(u8, pl.event_type, "timeupdate")) 10 else 0;
            const plays_delta: u64 = if (std.mem.eql(u8, pl.event_type, "start")) 1 else 0;
            if (seconds_delta > 0 or plays_delta > 0) {
                try self.recordWatchBucketLocked(pl.username, .movie, pl.movie_id, @divFloor(pl.timestamp, 3600), seconds_delta, plays_delta, pl.timestamp);
            }
        }
        for (val.episode_playback_logs) |epl| {
            const seconds_delta: u64 = if (std.mem.eql(u8, epl.event_type, "progress") or std.mem.eql(u8, epl.event_type, "timeupdate")) 10 else 0;
            const plays_delta: u64 = if (std.mem.eql(u8, epl.event_type, "start")) 1 else 0;
            if (seconds_delta > 0 or plays_delta > 0) {
                try self.recordWatchBucketLocked(epl.username, .episode, epl.episode_id, @divFloor(epl.timestamp, 3600), seconds_delta, plays_delta, epl.timestamp);
            }
        }
        self.uncompacted_wal_records += 1;
        std.debug.print(
            "LogsStorage: migrated {d} movie logs and {d} episode logs into {d} watch-time buckets.\n",
            .{ val.playback_logs.len, val.episode_playback_logs.len, self.watch_time_buckets.count() },
        );
    }

    for (val.login_logs) |ll| {
        try self.login_logs.append(ll);
    }

    return true;
}

pub fn load(self: *LogsStorage) !bool {
    self.writeLock();
    defer self.writeUnlock();

    const loaded_snap = self.loadSnapshot() catch |err| blk: {
        if (err == error.FileNotFound) break :blk false;
        self.snapshot_load_failed = true;
        std.debug.print("LogsStorage: error loading snapshot {s}: {} (refusing to overwrite existing snapshot)\n", .{ self.file_path, err });
        break :blk false;
    };

    const replayed_count = self.replayWal() catch |err| blk: {
        std.debug.print("LogsStorage: error replaying WAL {s}: {}\n", .{ self.wal_path, err });
        break :blk 0;
    };

    if (!self.snapshot_load_failed and (replayed_count > 0 or self.uncompacted_wal_records > 0)) {
        self.snapshotLocked() catch {};
    }

    return loaded_snap or (replayed_count > 0);
}
