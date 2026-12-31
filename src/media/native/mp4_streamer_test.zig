const std = @import("std");
const isobmff = @import("isobmff.zig");
const fmp4_muxer = @import("fmp4_muxer.zig");
const mp4_streamer = @import("mp4_streamer.zig");

const ElstEntrySpec = struct {
    segment_duration: u64,
    media_time: i64,
};

fn buildElstEdtsBox(
    allocator: std.mem.Allocator,
    version: u8,
    entries: []const ElstEntrySpec,
) ![]u8 {
    var elst_payload = std.ArrayList(u8).empty;
    defer elst_payload.deinit(allocator);

    var hdr: [8]u8 = @splat(0);
    hdr[0] = version;
    std.mem.writeInt(u32, hdr[4..8], @intCast(entries.len), .big);
    try elst_payload.appendSlice(allocator, &hdr);

    for (entries) |e| {
        if (version == 0) {
            var row: [12]u8 = @splat(0);
            std.mem.writeInt(u32, row[0..4], @intCast(e.segment_duration), .big);
            std.mem.writeInt(i32, row[4..8], @intCast(e.media_time), .big);
            std.mem.writeInt(i16, row[8..10], 1, .big); // media_rate_integer = 1
            try elst_payload.appendSlice(allocator, &row);
        } else {
            var row: [20]u8 = @splat(0);
            std.mem.writeInt(u64, row[0..8], e.segment_duration, .big);
            std.mem.writeInt(i64, row[8..16], e.media_time, .big);
            std.mem.writeInt(i16, row[16..18], 1, .big); // media_rate_integer = 1
            try elst_payload.appendSlice(allocator, &row);
        }
    }

    var edts_payload = std.ArrayList(u8).empty;
    defer edts_payload.deinit(allocator);
    try fmp4_muxer.appendBox(&edts_payload, allocator, "elst", elst_payload.items);

    var edts_box = std.ArrayList(u8).empty;
    errdefer edts_box.deinit(allocator);
    try fmp4_muxer.appendBox(&edts_box, allocator, "edts", edts_payload.items);
    return try edts_box.toOwnedSlice(allocator);
}

fn buildSyntheticTrakBox(
    allocator: std.mem.Allocator,
    track_id: u32,
    handler: *const [4]u8,
    timescale: u32,
    sample_count: u32,
    sample_delta: u32,
    ctts_offset: i32,
    sync_samples: ?[]const u32,
    edts_box: ?[]const u8,
) ![]u8 {
    var trak_payload = std.ArrayList(u8).empty;
    defer trak_payload.deinit(allocator);

    // tkhd v0
    var tkhd: [84]u8 = @splat(0);
    tkhd[3] = 0x07;
    std.mem.writeInt(u32, tkhd[12..16], track_id, .big);
    try fmp4_muxer.appendBox(&trak_payload, allocator, "tkhd", &tkhd);

    if (edts_box) |eb| {
        try trak_payload.appendSlice(allocator, eb);
    }

    var mdia_payload = std.ArrayList(u8).empty;
    defer mdia_payload.deinit(allocator);

    // mdhd v0
    var mdhd: [24]u8 = @splat(0);
    std.mem.writeInt(u32, mdhd[12..16], timescale, .big);
    std.mem.writeInt(u32, mdhd[16..20], sample_count * sample_delta, .big);
    try fmp4_muxer.appendBox(&mdia_payload, allocator, "mdhd", &mdhd);

    // hdlr
    var hdlr: [24]u8 = @splat(0);
    @memcpy(hdlr[8..12], handler);
    try fmp4_muxer.appendBox(&mdia_payload, allocator, "hdlr", &hdlr);

    // stbl
    var stbl_payload = std.ArrayList(u8).empty;
    defer stbl_payload.deinit(allocator);

    // stts
    var stts: [16]u8 = @splat(0);
    std.mem.writeInt(u32, stts[4..8], 1, .big);
    std.mem.writeInt(u32, stts[8..12], sample_count, .big);
    std.mem.writeInt(u32, stts[12..16], sample_delta, .big);
    try fmp4_muxer.appendBox(&stbl_payload, allocator, "stts", &stts);

    // ctts (optional)
    if (ctts_offset != 0) {
        var ctts: [16]u8 = @splat(0);
        std.mem.writeInt(u32, ctts[4..8], 1, .big);
        std.mem.writeInt(u32, ctts[8..12], sample_count, .big);
        std.mem.writeInt(u32, ctts[12..16], @bitCast(ctts_offset), .big);
        try fmp4_muxer.appendBox(&stbl_payload, allocator, "ctts", &ctts);
    }

    // stss (optional)
    if (sync_samples) |ss| {
        var stss = std.ArrayList(u8).empty;
        defer stss.deinit(allocator);
        var sh: [8]u8 = @splat(0);
        std.mem.writeInt(u32, sh[4..8], @intCast(ss.len), .big);
        try stss.appendSlice(allocator, &sh);
        for (ss) |s_idx| {
            var row: [4]u8 = undefined;
            std.mem.writeInt(u32, &row, s_idx, .big);
            try stss.appendSlice(allocator, &row);
        }
        try fmp4_muxer.appendBox(&stbl_payload, allocator, "stss", stss.items);
    }

    // stsc (1 chunk containing all samples)
    var stsc: [20]u8 = @splat(0);
    std.mem.writeInt(u32, stsc[4..8], 1, .big);
    std.mem.writeInt(u32, stsc[8..12], 1, .big);
    std.mem.writeInt(u32, stsc[12..16], sample_count, .big);
    std.mem.writeInt(u32, stsc[16..20], 1, .big);
    try fmp4_muxer.appendBox(&stbl_payload, allocator, "stsc", &stsc);

    // stsz (uniform 16 bytes)
    var stsz: [12]u8 = @splat(0);
    std.mem.writeInt(u32, stsz[4..8], 16, .big);
    std.mem.writeInt(u32, stsz[8..12], sample_count, .big);
    try fmp4_muxer.appendBox(&stbl_payload, allocator, "stsz", &stsz);

    // stco (dummy offset)
    var stco: [12]u8 = @splat(0);
    std.mem.writeInt(u32, stco[4..8], 1, .big);
    std.mem.writeInt(u32, stco[8..12], 64, .big);
    try fmp4_muxer.appendBox(&stbl_payload, allocator, "stco", &stco);

    var minf_payload = std.ArrayList(u8).empty;
    defer minf_payload.deinit(allocator);
    try fmp4_muxer.appendBox(&minf_payload, allocator, "stbl", stbl_payload.items);
    try fmp4_muxer.appendBox(&mdia_payload, allocator, "minf", minf_payload.items);
    try fmp4_muxer.appendBox(&trak_payload, allocator, "mdia", mdia_payload.items);

    var trak_box = std.ArrayList(u8).empty;
    errdefer trak_box.deinit(allocator);
    try fmp4_muxer.appendBox(&trak_box, allocator, "trak", trak_payload.items);
    return try trak_box.toOwnedSlice(allocator);
}

fn buildSyntheticMp4(
    allocator: std.mem.Allocator,
    movie_timescale: u32,
    traks: []const []const u8,
) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);

    const ftyp = [_]u8{ 'i', 's', 'o', 'm', 0, 0, 0x02, 0, 'i', 's', 'o', 'm' };
    try fmp4_muxer.appendBox(&out, allocator, "ftyp", &ftyp);

    var moov = std.ArrayList(u8).empty;
    defer moov.deinit(allocator);

    var mvhd: [100]u8 = @splat(0);
    std.mem.writeInt(u32, mvhd[12..16], movie_timescale, .big);
    try fmp4_muxer.appendBox(&moov, allocator, "mvhd", &mvhd);

    for (traks) |t| try moov.appendSlice(allocator, t);
    try fmp4_muxer.appendBox(&out, allocator, "moov", moov.items);
    return try out.toOwnedSlice(allocator);
}

fn writeTempMp4(io: std.Io, path: [:0]const u8, data: []const u8) !void {
    std.Io.Dir.cwd().createDirPath(io, "tmp") catch {};
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

fn makeSyntheticSamples(
    allocator: std.mem.Allocator,
    count: usize,
    delta: u32,
    timescale: u32,
    ctts_offset: i32,
    sync_every: usize,
    edit_shift_sec: f64,
) ![]isobmff.MediaSample {
    const arr = try allocator.alloc(isobmff.MediaSample, count);
    const ts_f: f64 = @floatFromInt(timescale);
    for (arr, 0..) |*s, i| {
        const dts: u64 = @as(u64, i) * delta;
        const pts_i64: i64 = @as(i64, @intCast(dts)) + ctts_offset;
        const pts: u64 = if (pts_i64 >= 0) @intCast(pts_i64) else 0;
        s.* = .{
            .dts_delta = delta,
            .dts = dts,
            .pts = pts,
            .pts_sec = @as(f64, @floatFromInt(pts)) / ts_f + edit_shift_sec,
            .offset = 0,
            .size = 100,
            .is_sync = if (sync_every == 0) true else (i % sync_every == 0),
            .ctts_offset = ctts_offset,
        };
    }
    return arr;
}

test "parseMp4Media and fMP4 init segment on test_subs.mp4" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const f = std.Io.Dir.cwd().openFile(io, "tests/test_subs.mp4", .{ .mode = .read_only }) catch return;
    f.close(io);

    var media = try isobmff.parseMp4Media(allocator, io, "tests/test_subs.mp4");
    defer media.deinit(allocator);

    try std.testing.expect(media.video_track != null);
    const vt = media.video_track.?;
    try std.testing.expect(vt.samples.len > 0);
    try std.testing.expect(vt.width > 0);
    try std.testing.expect(vt.height > 0);
    try std.testing.expect(vt.stsd_raw.len > 0);

    try std.testing.expect(media.audio_tracks.len > 0);
    const at = media.audio_tracks[0];
    try std.testing.expect(at.samples.len > 0);
    try std.testing.expect(at.stsd_raw.len > 0);

    // Test building init segment
    const init_seg = try fmp4_muxer.buildInitSegment(allocator, vt, at);
    defer allocator.free(init_seg);

    try std.testing.expect(std.mem.startsWith(u8, init_seg[4..8], "ftyp"));
    try std.testing.expect(std.mem.indexOf(u8, init_seg, "moov") != null);
    try std.testing.expect(std.mem.indexOf(u8, init_seg, "mvex") != null);
}

test "MED-03: parseStsdAudioParams reads channelcount at [40..42] and samplerate at [48..52]" {
    const allocator = std.testing.allocator;
    const stsd_6ch = try isobmff.buildAacStsd(allocator, &[_]u8{ 0x11, 0xB0 }, 6, 48000);
    defer allocator.free(stsd_6ch);

    const params = mp4_streamer.parseStsdAudioParams(stsd_6ch, 44100);
    try std.testing.expectEqualStrings("mp4a", &params.fourcc);
    try std.testing.expectEqual(@as(u16, 6), params.channels);
    try std.testing.expectEqual(@as(u32, 48000), params.sample_rate);
}

test "MED-20: parseMp4Media parses elst v0 and shifts sample pts_sec" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const tmp_path = "tmp/test_mp4_elst_v0.mp4";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    const v_edts = try buildElstEdtsBox(allocator, 0, &.{
        .{ .segment_duration = 5000, .media_time = 2002 },
    });
    defer allocator.free(v_edts);

    const a_edts = try buildElstEdtsBox(allocator, 0, &.{
        .{ .segment_duration = 500, .media_time = -1 },
        .{ .segment_duration = 4500, .media_time = 2112 },
    });
    defer allocator.free(a_edts);

    const v_trak = try buildSyntheticTrakBox(allocator, 1, "vide", 24000, 48, 1001, 2002, &.{ 1, 25 }, v_edts);
    defer allocator.free(v_trak);
    const a_trak = try buildSyntheticTrakBox(allocator, 2, "soun", 48000, 100, 1024, 0, null, a_edts);
    defer allocator.free(a_trak);

    const mp4_bytes = try buildSyntheticMp4(allocator, 1000, &.{ v_trak, a_trak });
    defer allocator.free(mp4_bytes);
    try writeTempMp4(io, tmp_path, mp4_bytes);

    var media = try isobmff.parseMp4Media(allocator, io, tmp_path);
    defer media.deinit(allocator);

    const vt = media.video_track.?;
    try std.testing.expect(vt.edit_list.has_edit_list);
    try std.testing.expectEqual(@as(u64, 0), vt.edit_list.empty_duration_movie_ticks);
    try std.testing.expectEqual(@as(i64, 2002), vt.edit_list.media_time_offset);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), vt.samples[0].pts_sec, 1e-9);

    const at = media.audio_tracks[0];
    try std.testing.expect(at.edit_list.has_edit_list);
    try std.testing.expectEqual(@as(u64, 500), at.edit_list.empty_duration_movie_ticks);
    try std.testing.expectEqual(@as(i64, 2112), at.edit_list.media_time_offset);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5 - (2112.0 / 48000.0)), at.samples[0].pts_sec, 1e-9);

    // findMp4KeyframePts reflects the elst media_time offset
    const kf_pts = try isobmff.findMp4KeyframePts(allocator, io, tmp_path, 1.5);
    try std.testing.expectApproxEqAbs(@as(f64, 24.0 * 1001.0 / 24000.0), kf_pts, 1e-9);
}

test "MED-20: parseMp4Media parses elst v1 (64-bit) with multiple leading empty edits" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const tmp_path = "tmp/test_mp4_elst_v1.mp4";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    const big_media_time: i64 = @as(i64, std.math.maxInt(u32)) + 1024;
    const a_edts = try buildElstEdtsBox(allocator, 1, &.{
        .{ .segment_duration = 300, .media_time = -1 },
        .{ .segment_duration = 200, .media_time = -1 },
        .{ .segment_duration = 5000, .media_time = big_media_time },
    });
    defer allocator.free(a_edts);

    const a_trak = try buildSyntheticTrakBox(allocator, 1, "soun", 48000, 10, 1024, 0, null, a_edts);
    defer allocator.free(a_trak);

    const mp4_bytes = try buildSyntheticMp4(allocator, 1000, &.{a_trak});
    defer allocator.free(mp4_bytes);
    try writeTempMp4(io, tmp_path, mp4_bytes);

    var media = try isobmff.parseMp4Media(allocator, io, tmp_path);
    defer media.deinit(allocator);

    const at = media.audio_tracks[0];
    try std.testing.expect(at.edit_list.has_edit_list);
    try std.testing.expectEqual(@as(u64, 500), at.edit_list.empty_duration_movie_ticks);
    try std.testing.expectEqual(big_media_time, at.edit_list.media_time_offset);
    try std.testing.expectEqual(@as(i64, 24000 - big_media_time), at.edit_list.shiftTicks(1000, 48000));
}

test "MED-20: computeSeekAlignment aligns A/V timestamps across edit lists" {
    const allocator = std.testing.allocator;

    // 1. Video B-frame ctts=+2002 + elst media_time=2002 (24000 Hz) with unshifted 48000 Hz audio
    {
        const v_edit = isobmff.EditListInfo{ .media_time_offset = 2002, .has_edit_list = true };
        const v_samples = try makeSyntheticSamples(allocator, 48, 1001, 24000, 2002, 24, v_edit.shiftSec(1000, 24000));
        defer allocator.free(v_samples);
        const a_samples = try makeSyntheticSamples(allocator, 100, 1024, 48000, 0, 0, 0.0);
        defer allocator.free(a_samples);

        const vt = isobmff.Mp4MediaTrack{
            .track_id = 1,
            .stream_idx = 0,
            .handler_type = "vide".*,
            .timescale = 24000,
            .duration = 0,
            .edit_list = v_edit,
            .stsd_raw = &.{},
            .samples = v_samples,
            .sync_sample_indices = &.{},
        };
        const at = isobmff.Mp4MediaTrack{
            .track_id = 2,
            .stream_idx = 1,
            .handler_type = "soun".*,
            .timescale = 48000,
            .duration = 0,
            .stsd_raw = &.{},
            .samples = a_samples,
            .sync_sample_indices = &.{},
        };

        const align_res = mp4_streamer.computeSeekAlignment(1000, vt, at, 0.0);
        try std.testing.expectEqual(@as(usize, 0), align_res.start_v_idx);
        try std.testing.expectEqual(@as(usize, 0), align_res.start_a_idx);
        try std.testing.expectEqual(@as(i64, -4004), align_res.seek_base_audio_dts);
        try std.testing.expectEqual(@as(u64, 4004), align_res.initial_audio_offset_ticks);

        const mse_v_pts = 2002.0 / 24000.0;
        const mse_a_pts = @as(f64, @floatFromInt(align_res.initial_audio_offset_ticks)) / 48000.0;
        try std.testing.expectApproxEqAbs(mse_v_pts, mse_a_pts, 1e-9);
    }

    // 2. Audio AAC priming delay media_time=2112 (48000 Hz) skips priming frames 0..2
    {
        const a_edit = isobmff.EditListInfo{ .media_time_offset = 2112, .has_edit_list = true };
        const v_samples = try makeSyntheticSamples(allocator, 48, 1000, 24000, 0, 24, 0.0);
        defer allocator.free(v_samples);
        const a_samples = try makeSyntheticSamples(allocator, 100, 1024, 48000, 0, 0, a_edit.shiftSec(1000, 48000));
        defer allocator.free(a_samples);

        const vt = isobmff.Mp4MediaTrack{
            .track_id = 1,
            .stream_idx = 0,
            .handler_type = "vide".*,
            .timescale = 24000,
            .duration = 0,
            .stsd_raw = &.{},
            .samples = v_samples,
            .sync_sample_indices = &.{},
        };
        const at = isobmff.Mp4MediaTrack{
            .track_id = 2,
            .stream_idx = 1,
            .handler_type = "soun".*,
            .timescale = 48000,
            .duration = 0,
            .edit_list = a_edit,
            .stsd_raw = &.{},
            .samples = a_samples,
            .sync_sample_indices = &.{},
        };

        const align_res = mp4_streamer.computeSeekAlignment(1000, vt, at, 0.0);
        try std.testing.expectEqual(@as(usize, 3), align_res.start_a_idx);
        try std.testing.expectEqual(@as(i64, 2112), align_res.seek_base_audio_dts);
        try std.testing.expectEqual(@as(u64, 960), align_res.initial_audio_offset_ticks);
    }

    // 3. Audio empty-edit delay 500ms (mvhd=1000) -> base_audio_dts = +24000
    {
        const a_edit = isobmff.EditListInfo{ .empty_duration_movie_ticks = 500, .has_edit_list = true };
        const v_samples = try makeSyntheticSamples(allocator, 48, 1000, 24000, 0, 24, 0.0);
        defer allocator.free(v_samples);
        const a_samples = try makeSyntheticSamples(allocator, 100, 1024, 48000, 0, 0, a_edit.shiftSec(1000, 48000));
        defer allocator.free(a_samples);

        const vt = isobmff.Mp4MediaTrack{ .track_id = 1, .stream_idx = 0, .handler_type = "vide".*, .timescale = 24000, .duration = 0, .stsd_raw = &.{}, .samples = v_samples, .sync_sample_indices = &.{} };
        const at = isobmff.Mp4MediaTrack{ .track_id = 2, .stream_idx = 1, .handler_type = "soun".*, .timescale = 48000, .duration = 0, .edit_list = a_edit, .stsd_raw = &.{}, .samples = a_samples, .sync_sample_indices = &.{} };

        const align_res = mp4_streamer.computeSeekAlignment(1000, vt, at, 0.0);
        try std.testing.expectEqual(@as(usize, 0), align_res.start_a_idx);
        try std.testing.expectEqual(@as(i64, -24000), align_res.seek_base_audio_dts);
        try std.testing.expectEqual(@as(u64, 24000), align_res.initial_audio_offset_ticks);
    }

    // 4. Video empty-edit delay 500ms (mvhd=1000) -> audio skips first 500ms
    {
        const v_edit = isobmff.EditListInfo{ .empty_duration_movie_ticks = 500, .has_edit_list = true };
        const v_samples = try makeSyntheticSamples(allocator, 48, 1000, 24000, 0, 24, v_edit.shiftSec(1000, 24000));
        defer allocator.free(v_samples);
        const a_samples = try makeSyntheticSamples(allocator, 100, 1024, 48000, 0, 0, 0.0);
        defer allocator.free(a_samples);

        const vt = isobmff.Mp4MediaTrack{ .track_id = 1, .stream_idx = 0, .handler_type = "vide".*, .timescale = 24000, .duration = 0, .edit_list = v_edit, .stsd_raw = &.{}, .samples = v_samples, .sync_sample_indices = &.{} };
        const at = isobmff.Mp4MediaTrack{ .track_id = 2, .stream_idx = 1, .handler_type = "soun".*, .timescale = 48000, .duration = 0, .stsd_raw = &.{}, .samples = a_samples, .sync_sample_indices = &.{} };

        const align_res = mp4_streamer.computeSeekAlignment(1000, vt, at, 0.0);
        try std.testing.expectEqual(@as(i64, 24000), align_res.seek_base_audio_dts);
        try std.testing.expectEqual(@as(usize, 24), align_res.start_a_idx); // 24 * 1024 = 24576 >= 24000
        try std.testing.expectEqual(@as(u64, 576), align_res.initial_audio_offset_ticks);
    }

    // 5. Mid-stream seek (start_time = 2.0) with combined video + audio edit lists
    {
        const v_edit = isobmff.EditListInfo{ .media_time_offset = 2000, .has_edit_list = true };
        const a_edit = isobmff.EditListInfo{ .empty_duration_movie_ticks = 250, .media_time_offset = 1024, .has_edit_list = true };
        const v_samples = try makeSyntheticSamples(allocator, 96, 1000, 24000, 2000, 24, v_edit.shiftSec(1000, 24000));
        defer allocator.free(v_samples);
        const a_samples = try makeSyntheticSamples(allocator, 200, 1024, 48000, 0, 0, a_edit.shiftSec(1000, 48000));
        defer allocator.free(a_samples);

        const vt = isobmff.Mp4MediaTrack{ .track_id = 1, .stream_idx = 0, .handler_type = "vide".*, .timescale = 24000, .duration = 0, .edit_list = v_edit, .stsd_raw = &.{}, .samples = v_samples, .sync_sample_indices = &.{} };
        const at = isobmff.Mp4MediaTrack{ .track_id = 2, .stream_idx = 1, .handler_type = "soun".*, .timescale = 48000, .duration = 0, .edit_list = a_edit, .stsd_raw = &.{}, .samples = a_samples, .sync_sample_indices = &.{} };

        const align_res = mp4_streamer.computeSeekAlignment(1000, vt, at, 2.0);
        try std.testing.expectEqual(@as(usize, 48), align_res.start_v_idx); // pts_sec = 2.0
        const expected_v_mse = @as(f64, @floatFromInt(vt.samples[align_res.start_v_idx].ctts_offset)) / 24000.0;
        const actual_a_mse = (at.samples[align_res.start_a_idx].pts_sec - vt.samples[align_res.start_v_idx].pts_sec) + expected_v_mse;
        const emitted_a_mse = @as(f64, @floatFromInt(align_res.initial_audio_offset_ticks)) / 48000.0;
        try std.testing.expectApproxEqAbs(actual_a_mse, emitted_a_mse, 1e-6);
    }
}
