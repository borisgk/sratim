const std = @import("std");
const isobmff = @import("../isobmff.zig");
const track_parser = @import("../mkv/track_parser.zig");
const block_reader_mod = @import("../mkv/block_reader.zig");
const cues = @import("../cues.zig");
const native_metadata = @import("../metadata.zig");

pub const VideoCodec = enum {
    h264,
    hevc,
    av1,
    unsupported,
};

pub const SampledKeyframes = struct {
    codec: VideoCodec,
    extradata: []u8, // Raw avcC or hvcC configuration record
    packets: [][]u8, // Raw length-prefixed IDR keyframe packets

    pub fn deinit(self: *SampledKeyframes, allocator: std.mem.Allocator) void {
        allocator.free(self.extradata);
        for (self.packets) |p| allocator.free(p);
        allocator.free(self.packets);
    }
};

const MAX_PACKET_BYTES: usize = 8 * 1024 * 1024;

/// Finds a child box (e.g. "avcC" or "hvcC") inside a raw MP4 stsd visual sample entry.
fn extractMp4CodecConfig(stsd_raw: []const u8) ?struct { codec: VideoCodec, extradata: []const u8 } {
    // stsd_raw layout: 8-byte box header (size+"stsd") + 8-byte FullBox (version/flags+entry_count) = 16 bytes
    // VisualSampleEntry: 8 bytes size+fourcc, 78 bytes fixed visual fields (total 86 bytes from entry start)
    if (stsd_raw.len < 16 + 86) return null;
    const entry = stsd_raw[16..];
    const fourcc = entry[4..8];

    const codec: VideoCodec = if (std.mem.eql(u8, fourcc, "avc1") or std.mem.eql(u8, fourcc, "avc3"))
        .h264
    else if (std.mem.eql(u8, fourcc, "hvc1") or std.mem.eql(u8, fourcc, "hev1"))
        .hevc
    else if (std.mem.eql(u8, fourcc, "av01"))
        .av1
    else
        return null;

    const target_box: *const [4]u8 = switch (codec) {
        .h264 => "avcC",
        .hevc => "hvcC",
        .av1 => "av1C",
        .unsupported => return null,
    };

    var off: usize = 86;
    while (off + 8 <= entry.len) {
        const box_size = std.mem.readInt(u32, entry[off..][0..4], .big);
        if (box_size < 8 or off + box_size > entry.len) break;
        if (std.mem.eql(u8, entry[off + 4 .. off + 8], target_box)) {
            return .{ .codec = codec, .extradata = entry[off + 8 .. off + box_size] };
        }
        off += box_size;
    }
    return null;
}

/// Extracts up to `max_frames` evenly-spaced IDR keyframes between 10% and 50% of duration
/// from an MP4 or MKV container file.
pub fn sampleKeyframes(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    max_frames: usize,
) !SampledKeyframes {
    if (max_frames == 0) return error.InvalidArguments;
    const ext = std.fs.path.extension(file_path);
    if (std.ascii.eqlIgnoreCase(ext, ".mkv") or std.ascii.eqlIgnoreCase(ext, ".webm")) {
        return sampleMkvKeyframes(allocator, io, file_path, max_frames);
    } else if (std.ascii.eqlIgnoreCase(ext, ".mp4") or std.ascii.eqlIgnoreCase(ext, ".m4v") or std.ascii.eqlIgnoreCase(ext, ".mov")) {
        return sampleMp4Keyframes(allocator, io, file_path, max_frames);
    }
    return error.UnsupportedContainer;
}

fn sampleMp4Keyframes(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    max_frames: usize,
) !SampledKeyframes {
    var media = try isobmff.parseMp4Media(allocator, io, file_path);
    defer media.deinit(allocator);

    const vtrk = media.video_track orelse return error.NoVideoTrack;
    const cfg = extractMp4CodecConfig(vtrk.stsd_raw) orelse return error.UnsupportedVideoCodec;
    if (cfg.codec != .h264 and cfg.codec != .hevc and cfg.codec != .av1) return error.UnsupportedVideoCodec;

    // Collect candidate sync sample indices (0-based into vtrk.samples)
    var sync_indices = std.ArrayList(usize).empty;
    defer sync_indices.deinit(allocator);

    if (vtrk.sync_sample_indices.len > 0) {
        for (vtrk.sync_sample_indices) |one_based| {
            if (one_based > 0 and one_based <= vtrk.samples.len) {
                try sync_indices.append(allocator, @intCast(one_based - 1));
            }
        }
    } else {
        for (vtrk.samples, 0..) |s, idx| {
            if (s.is_sync) try sync_indices.append(allocator, idx);
        }
    }
    if (sync_indices.items.len == 0) return error.NoKeyframesFound;

    // Select up to `max_frames` evenly spaced across 10%..50% (falling back to full range if sparse)
    const total = sync_indices.items.len;
    const start_pos: usize = if (total >= 4) total / 10 else 0;
    const end_pos: usize = if (total >= 4) @max(start_pos + 1, total / 2) else total;
    const span = end_pos - start_pos;
    const pick_count = @min(max_frames, span);

    const file = try std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only });
    defer file.close(io);
    var file_buf: [65536]u8 = undefined;
    var reader = file.reader(io, &file_buf);

    var packets = std.ArrayList([]u8).empty;
    errdefer {
        for (packets.items) |p| allocator.free(p);
        packets.deinit(allocator);
    }

    var last_idx: ?usize = null;
    for (0..pick_count) |k| {
        const rel = if (pick_count > 1) (k * (span - 1)) / (pick_count - 1) else 0;
        const sample_idx = sync_indices.items[start_pos + rel];
        if (last_idx != null and last_idx.? == sample_idx) continue;
        last_idx = sample_idx;

        const sample = vtrk.samples[sample_idx];
        if (sample.size == 0 or sample.size > MAX_PACKET_BYTES) continue;

        try reader.seekTo(sample.offset);
        const buf = try allocator.alloc(u8, sample.size);
        errdefer allocator.free(buf);
        try reader.interface.readSliceAll(buf);
        try packets.append(allocator, buf);
    }

    if (packets.items.len == 0) return error.NoKeyframesFound;

    return .{
        .codec = cfg.codec,
        .extradata = try allocator.dupe(u8, cfg.extradata),
        .packets = try packets.toOwnedSlice(allocator),
    };
}

fn sampleMkvKeyframes(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    max_frames: usize,
) !SampledKeyframes {
    const tracks = try track_parser.parseMkvTracks(allocator, io, file_path);
    defer {
        for (tracks) |*t| t.deinit(allocator);
        allocator.free(tracks);
    }

    var vtrk_opt: ?track_parser.MkvTrackInfo = null;
    for (tracks) |t| {
        if (t.track_type == .Video) {
            vtrk_opt = t;
            break;
        }
    }
    const vtrk = vtrk_opt orelse return error.NoVideoTrack;
    if (vtrk.has_content_encoding) return error.UnsupportedVideoCodec;

    const codec: VideoCodec = if (std.mem.eql(u8, vtrk.codec_id, "V_MPEG4/ISO/AVC"))
        .h264
    else if (std.mem.eql(u8, vtrk.codec_id, "V_MPEGH/ISO/HEVC"))
        .hevc
    else if (std.mem.eql(u8, vtrk.codec_id, "V_AV1"))
        .av1
    else
        return error.UnsupportedVideoCodec;

    if (codec != .h264 and codec != .hevc and codec != .av1) return error.UnsupportedVideoCodec;
    const extradata_src = vtrk.codec_private orelse if (codec == .av1) "" else return error.MissingExtradata;

    const file_path_z = try allocator.dupeSentinel(u8, file_path, 0);
    defer allocator.free(file_path_z);
    const meta = native_metadata.getMediaInfoWithOptions(allocator, io, file_path_z, .{
        .include_subtitles = false,
        .detect_und_subtitles = false,
    }) catch null;
    defer if (meta) |m| m.deinit(allocator);
    const duration_sec: f64 = if (meta) |m| m.duration else 0.0;

    const tc_scale_ns = track_parser.parseMkvTimecodeScale(io, file_path);

    const file = try std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only });
    defer file.close(io);
    var file_buf: [65536]u8 = undefined;
    var reader = file.reader(io, &file_buf);

    var packets = std.ArrayList([]u8).empty;
    errdefer {
        for (packets.items) |p| allocator.free(p);
        packets.deinit(allocator);
    }

    var seen_offsets = std.AutoHashMap(u64, void).init(allocator);
    defer seen_offsets.deinit();

    // If duration is known and > 2s, seek across 10%..50%; otherwise read first few keyframes sequentially
    const num_targets = if (duration_sec > 2.0) max_frames else 1;
    for (0..num_targets) |k| {
        const frac: f64 = if (num_targets > 1)
            0.10 + (0.40 * @as(f64, @floatFromInt(k))) / @as(f64, @floatFromInt(num_targets - 1))
        else
            0.0;
        const target_sec = duration_sec * frac;

        const seek_res = cues.findCueSeekPosition(io, file_path, target_sec) catch continue;
        if (seek_res.cluster_offset == 0) continue;
        if (seen_offsets.contains(seek_res.cluster_offset)) continue;
        try seen_offsets.put(seek_res.cluster_offset, {});

        try reader.seekTo(seek_res.cluster_offset);
        var cur_pos = seek_res.cluster_offset;
        var br = block_reader_mod.BlockReader.init(&reader.interface, tc_scale_ns);

        var blocks_scanned: usize = 0;
        while (blocks_scanned < 512) : (blocks_scanned += 1) {
            const blk = (br.readNextBlock(&cur_pos) catch break) orelse break;
            if (blk.track_num == vtrk.track_num and blk.is_keyframe) {
                if (blk.payload_size == 0 or blk.payload_size > MAX_PACKET_BYTES) break;
                const payload_buf = try allocator.alloc(u8, blk.payload_size);
                errdefer allocator.free(payload_buf);
                try reader.seekTo(blk.payload_offset);
                try reader.interface.readSliceAll(payload_buf);
                try packets.append(allocator, payload_buf);
                break;
            }
        }
    }

    if (packets.items.len == 0) return error.NoKeyframesFound;

    return .{
        .codec = codec,
        .extradata = try allocator.dupe(u8, extradata_src),
        .packets = try packets.toOwnedSlice(allocator),
    };
}

test "sampleKeyframes extracts H.264 and HEVC keyframes from test fixtures" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var h264 = try sampleKeyframes(allocator, io, "tests/fixtures/h264_multi_audio.mkv", 4);
    defer h264.deinit(allocator);
    try std.testing.expectEqual(VideoCodec.h264, h264.codec);
    try std.testing.expect(h264.extradata.len > 6);
    try std.testing.expect(h264.packets.len >= 1);

    var hevc = try sampleKeyframes(allocator, io, "tests/fixtures/hevc_aac.mkv", 4);
    defer hevc.deinit(allocator);
    try std.testing.expectEqual(VideoCodec.hevc, hevc.codec);
    try std.testing.expect(hevc.extradata.len > 22);
    try std.testing.expect(hevc.packets.len >= 1);

    var mp4 = try sampleKeyframes(allocator, io, "tests/fixtures/subs_movtext.mp4", 4);
    defer mp4.deinit(allocator);
    try std.testing.expectEqual(VideoCodec.h264, mp4.codec);
    try std.testing.expect(mp4.extradata.len > 6);
    try std.testing.expect(mp4.packets.len >= 1);

    var av1 = try sampleKeyframes(allocator, io, "tests/fixtures/av1_10bit_aac.mkv", 4);
    defer av1.deinit(allocator);
    try std.testing.expectEqual(VideoCodec.av1, av1.codec);
    try std.testing.expect(av1.packets.len >= 1);
}
