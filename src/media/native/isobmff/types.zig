const std = @import("std");

pub const BoxHeader = struct {
    type: [4]u8,
    size: u64,
    header_size: usize,
    data_offset: u64,

    pub fn dataSize(self: BoxHeader) u64 {
        if (self.size == std.math.maxInt(u64)) return std.math.maxInt(u64);
        return if (self.size >= self.header_size) self.size - self.header_size else 0;
    }
};

pub const SttsEntry = struct {
    count: u32,
    delta: u32,
};

pub const CttsEntry = struct {
    count: u32,
    offset: i32,
};

pub const StscEntry = struct {
    first_chunk: u32,
    samples_per_chunk: u32,
    sample_desc_index: u32,
};

pub const SubtitleSample = struct {
    start_sec: f64,
    end_sec: f64,
    offset: u64,
    size: u32,
};

pub const Mp4SubtitleTrack = struct {
    track_id: u32,
    stream_idx: usize,
    handler_type: [4]u8,
    timescale: u32,
    format: [4]u8,
    samples: []SubtitleSample,

    pub fn deinit(self: *Mp4SubtitleTrack, allocator: std.mem.Allocator) void {
        if (self.samples.len > 0) {
            allocator.free(self.samples);
        }
    }
};

pub const MediaSample = struct {
    dts_delta: u32,
    dts: u64,
    pts: u64,
    pts_sec: f64,
    offset: u64,
    size: u32,
    is_sync: bool,
    ctts_offset: i32 = 0,
};

pub const EditListInfo = struct {
    empty_duration_movie_ticks: u64 = 0,
    media_time_offset: i64 = 0,
    has_edit_list: bool = false,

    pub fn shiftTicks(self: EditListInfo, movie_timescale: u32, track_timescale: u32) i64 {
        if (!self.has_edit_list) return 0;
        const m_ts: i128 = if (movie_timescale > 0) movie_timescale else 1000;
        const t_ts: i128 = track_timescale;
        const delay_ticks: i128 = if (self.empty_duration_movie_ticks > 0 and t_ts > 0)
            @divTrunc(@as(i128, self.empty_duration_movie_ticks) * t_ts + @divTrunc(m_ts, 2), m_ts)
        else
            0;
        const shift: i128 = delay_ticks - @as(i128, self.media_time_offset);
        return std.math.cast(i64, shift) orelse if (shift > 0) std.math.maxInt(i64) else std.math.minInt(i64);
    }

    pub fn shiftSec(self: EditListInfo, movie_timescale: u32, track_timescale: u32) f64 {
        if (!self.has_edit_list) return 0.0;
        const m_ts: f64 = @floatFromInt(if (movie_timescale > 0) movie_timescale else 1000);
        const delay_sec = @as(f64, @floatFromInt(self.empty_duration_movie_ticks)) / m_ts;
        const media_sec = if (track_timescale > 0)
            @as(f64, @floatFromInt(self.media_time_offset)) / @as(f64, @floatFromInt(track_timescale))
        else
            0.0;
        return delay_sec - media_sec;
    }
};

pub const Mp4MediaTrack = struct {
    track_id: u32,
    stream_idx: usize,
    handler_type: [4]u8, // "vide", "soun", "sbtl"
    timescale: u32,
    duration: u64,
    width: u32 = 0,
    height: u32 = 0,
    volume: u16 = 0,
    language: [4]u8 = "und\x00".*,
    edit_list: EditListInfo = .{},
    stsd_raw: []u8,
    samples: []MediaSample,
    sync_sample_indices: []u32,

    pub fn deinit(self: *Mp4MediaTrack, allocator: std.mem.Allocator) void {
        if (self.stsd_raw.len > 0) allocator.free(self.stsd_raw);
        if (self.samples.len > 0) allocator.free(self.samples);
        if (self.sync_sample_indices.len > 0) allocator.free(self.sync_sample_indices);
    }
};

pub const Mp4SubtitleTrackInfo = struct {
    stream_idx: usize,
    track_id: u32,
    language: [4]u8 = "und\x00".*,
};

pub const Mp4Media = struct {
    timescale: u32,
    video_track: ?Mp4MediaTrack = null,
    audio_tracks: []Mp4MediaTrack,
    subtitle_tracks: []Mp4SubtitleTrackInfo = &.{},

    pub fn deinit(self: *Mp4Media, allocator: std.mem.Allocator) void {
        if (self.video_track) |*vt| vt.deinit(allocator);
        for (self.audio_tracks) |*at| at.deinit(allocator);
        if (self.audio_tracks.len > 0) allocator.free(self.audio_tracks);
        if (self.subtitle_tracks.len > 0) allocator.free(self.subtitle_tracks);
    }
};

pub const IdentityMatrix = [_]u8{
    0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00,
};
