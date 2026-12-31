const std = @import("std");
const isobmff = @import("isobmff.zig");
const fmp4_muxer = @import("fmp4_muxer.zig");
const streamer = @import("../streamer.zig");
const transcoder_mod = @import("../transcoder.zig");
const config_mod = @import("../../config.zig");

const StsdAudioParams = struct {
    fourcc: [4]u8 = "mp4a".*,
    channels: u16 = 2,
    sample_rate: u32 = 48000,
};

/// Parses AudioSampleEntry fields from raw `stsd` FullBox bytes (MED-03).
/// Layout: [0..16] stsd FullBox header, [16..20] entry size, [20..24] fourcc,
/// [24..40] reserved/dref/reserved2, [40..42] channelcount, [48..52] 16.16 samplerate.
pub fn parseStsdAudioParams(stsd_raw: []const u8, fallback_timescale: u32) StsdAudioParams {
    var params = StsdAudioParams{
        .sample_rate = if (fallback_timescale > 0) fallback_timescale else 48000,
    };
    if (stsd_raw.len >= 24) {
        params.fourcc = stsd_raw[20..24].*;
    }
    if (stsd_raw.len >= 42) {
        const ch = std.mem.readInt(u16, stsd_raw[40..42], .big);
        if (ch > 0) params.channels = ch;
    }
    if (stsd_raw.len >= 52) {
        const sr_fixed = std.mem.readInt(u32, stsd_raw[48..52], .big);
        const sr = sr_fixed >> 16;
        if (sr > 0) params.sample_rate = sr;
    }
    return params;
}

/// Checks whether an already parsed Mp4Media structure can be streamed natively.
pub fn canStreamParsedMp4(
    media: *const isobmff.Mp4Media,
    audio_idx_requested: c_int,
) bool {
    const video_track = media.video_track orelse return false;
    if (video_track.samples.len == 0) return false;

    var selected_audio_track: ?isobmff.Mp4MediaTrack = null;
    if (media.audio_tracks.len > 0) {
        if (audio_idx_requested >= 0) {
            for (media.audio_tracks) |at| {
                if (@as(c_int, @intCast(at.stream_idx)) == audio_idx_requested) {
                    selected_audio_track = at;
                    break;
                }
            }
        }
        if (selected_audio_track == null) {
            selected_audio_track = media.audio_tracks[0];
        }
    }

    if (selected_audio_track) |at| {
        const audio_params = parseStsdAudioParams(at.stsd_raw, at.timescale);
        if (!std.mem.eql(u8, &audio_params.fourcc, "mp4a") or audio_params.channels > 2) {
            if (!transcoder_mod.StreamAudioTranscoder.isNativeSupportedCodec(&audio_params.fourcc)) {
                return false;
            }
        }
    }

    return true;
}

pub const SeekAlignment = struct {
    start_v_idx: usize,
    start_a_idx: usize,
    seek_base_video_dts: u64,
    seek_base_audio_dts: i64,
    initial_audio_offset_ticks: u64,
};

/// Computes video/audio starting sample indices and base DTS origins aligned across
/// both tracks' MP4 `edts`/`elst` edit lists (MED-20).
pub fn computeSeekAlignment(
    movie_timescale: u32,
    video_track: isobmff.Mp4MediaTrack,
    audio_track_opt: ?isobmff.Mp4MediaTrack,
    start_time: f64,
) SeekAlignment {
    var start_v_idx: usize = 0;
    const target_start = @max(0.0, start_time);
    if (start_time > 0.0 or video_track.edit_list.has_edit_list) {
        var best_v_idx: usize = 0;
        for (video_track.samples, 0..) |s, idx| {
            if (s.is_sync) {
                if (s.pts_sec <= target_start) {
                    best_v_idx = idx;
                } else {
                    break;
                }
            }
        }
        start_v_idx = best_v_idx;
    }

    const seek_base_video_dts = video_track.samples[start_v_idx].dts;
    const v_start_movie_pts_sec = video_track.samples[start_v_idx].pts_sec;

    var start_a_idx: usize = 0;
    var seek_base_audio_dts: i64 = 0;
    var initial_audio_offset_ticks: u64 = 0;

    if (audio_track_opt) |at| {
        if (at.samples.len > 0) {
            const v_shift_ticks = video_track.edit_list.shiftTicks(movie_timescale, video_track.timescale);
            const v_origin_ticks: i128 = @as(i128, seek_base_video_dts) + @as(i128, v_shift_ticks);
            const scaled_origin_a_ticks: i128 = if (video_track.timescale > 0 and at.timescale > 0) blk: {
                const v_ts: i128 = video_track.timescale;
                const a_ts: i128 = at.timescale;
                const num = v_origin_ticks * a_ts;
                const half = @divTrunc(v_ts, 2);
                break :blk @divTrunc(if (num >= 0) num + half else num - half, v_ts);
            } else 0;

            const a_shift_ticks = at.edit_list.shiftTicks(movie_timescale, at.timescale);
            const seek_base_audio_dts_i128 = scaled_origin_a_ticks - @as(i128, a_shift_ticks);
            seek_base_audio_dts = std.math.cast(i64, seek_base_audio_dts_i128) orelse 0;

            var found_a = false;
            for (at.samples, 0..) |s, idx| {
                if (@as(i128, s.dts) >= seek_base_audio_dts_i128 and s.pts_sec >= v_start_movie_pts_sec - 1e-6) {
                    start_a_idx = idx;
                    const diff: i128 = @as(i128, s.dts) - seek_base_audio_dts_i128;
                    initial_audio_offset_ticks = if (diff > 0) @intCast(diff) else 0;
                    found_a = true;
                    break;
                }
            }
            if (!found_a) {
                start_a_idx = at.samples.len;
                initial_audio_offset_ticks = 0;
            }
        }
    }

    return .{
        .start_v_idx = start_v_idx,
        .start_a_idx = start_a_idx,
        .seek_base_video_dts = seek_base_video_dts,
        .seek_base_audio_dts = seek_base_audio_dts,
        .initial_audio_offset_ticks = initial_audio_offset_ticks,
    };
}

/// Checks whether an MP4 file can be streamed natively (valid tracks and supported audio).
pub fn canStreamMp4Natively(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    audio_idx_requested: c_int,
) bool {
    var media = isobmff.parseMp4Media(allocator, io, file_path) catch return false;
    defer media.deinit(allocator);
    return canStreamParsedMp4(&media, audio_idx_requested);
}

/// Slices an existing MP4 file into a byte-compatible fMP4 stream starting at the nearest keyframe.
pub fn streamMp4(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    start_time: f64,
    audio_idx_requested: c_int,
    http_ctx: *streamer.HttpStreamContext,
    audio_transcoder_mode: config_mod.EngineMode,
) !void {
    var media = try isobmff.parseMp4Media(allocator, io, file_path);
    defer media.deinit(allocator);
    return streamMp4WithMedia(allocator, io, file_path, media, start_time, audio_idx_requested, http_ctx, audio_transcoder_mode);
}

/// Slices an already parsed MP4 media structure into a byte-compatible fMP4 stream starting at the nearest keyframe.
pub fn streamMp4WithMedia(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    media: isobmff.Mp4Media,
    start_time: f64,
    audio_idx_requested: c_int,
    http_ctx: *streamer.HttpStreamContext,
    audio_transcoder_mode: config_mod.EngineMode,
) !void {
    _ = audio_transcoder_mode;
    const video_track = media.video_track orelse return error.NoVideoTrackFound;
    if (video_track.samples.len == 0) return error.NoVideoSamplesFound;

    // Select audio track
    var selected_audio_track: ?isobmff.Mp4MediaTrack = null;
    if (media.audio_tracks.len > 0) {
        if (audio_idx_requested >= 0) {
            for (media.audio_tracks) |at| {
                if (@as(c_int, @intCast(at.stream_idx)) == audio_idx_requested) {
                    selected_audio_track = at;
                    break;
                }
            }
        }
        if (selected_audio_track == null) {
            selected_audio_track = media.audio_tracks[0];
        }
    }

    // 1. Check if audio transcoding is required
    var needs_audio_transcode = false;
    var audio_params = StsdAudioParams{};

    if (selected_audio_track) |at| {
        audio_params = parseStsdAudioParams(at.stsd_raw, at.timescale);
        if (!std.mem.eql(u8, &audio_params.fourcc, "mp4a") or audio_params.channels > 2) {
            needs_audio_transcode = true;
        }
    }

    var audio_transcoder: ?*transcoder_mod.StreamAudioTranscoder = null;
    defer if (audio_transcoder) |atc| atc.deinit();

    var synthetic_aac_stsd: ?[]u8 = null;
    defer if (synthetic_aac_stsd) |s| allocator.free(s);

    var mux_audio_track_opt: ?isobmff.Mp4MediaTrack = selected_audio_track;

    if (selected_audio_track) |at| {
        if (needs_audio_transcode) {
            var audio_desc_buf: [128]u8 = undefined;
            const audio_desc = (if (std.mem.eql(u8, &audio_params.fourcc, "ac-3"))
                std.fmt.bufPrint(&audio_desc_buf, "Pure Zig AC-3 ({d}ch) -> Pure Zig AAC-LC", .{audio_params.channels})
            else if (std.mem.eql(u8, &audio_params.fourcc, "ec-3"))
                std.fmt.bufPrint(&audio_desc_buf, "Pure Zig E-AC-3 ({d}ch) -> Pure Zig AAC-LC", .{audio_params.channels})
            else
                std.fmt.bufPrint(&audio_desc_buf, "Native Audio Transcode ({s}, {d}ch)", .{ &audio_params.fourcc, audio_params.channels })) catch "Native Audio Transcode";
            streamer.logStreamStatus(file_path, audio_idx_requested, "Native MP4 Slicer", "Zero-copy passthrough", audio_desc);

            audio_transcoder = try transcoder_mod.StreamAudioTranscoder.initFromCodec(
                &audio_params.fourcc,
                null,
                audio_params.channels,
                audio_params.sample_rate,
                true,
            );
            synthetic_aac_stsd = try isobmff.buildAacStsd(allocator, &[_]u8{ 0x11, 0x90 }, 2, 48000);
            mux_audio_track_opt = isobmff.Mp4MediaTrack{
                .track_id = at.track_id,
                .stream_idx = at.stream_idx,
                .handler_type = at.handler_type,
                .timescale = 48000,
                .duration = 0,
                .stsd_raw = synthetic_aac_stsd.?,
                .samples = &.{},
                .sync_sample_indices = &.{},
            };
        } else {
            streamer.logStreamStatus(file_path, audio_idx_requested, "Native MP4 Slicer", "Zero-copy passthrough", "Zero-copy passthrough (Stereo AAC)");
        }
    } else {
        streamer.logStreamStatus(file_path, audio_idx_requested, "Native MP4 Slicer", "Zero-copy passthrough", "None (no audio track)");
    }

    // 2 & 3. Resolve seek start samples and edit-list-aligned base DTS origins (MED-20)
    const seek_align = computeSeekAlignment(media.timescale, video_track, selected_audio_track, start_time);
    const seek_base_video_dts = seek_align.seek_base_video_dts;

    // 4. Write Initialization Segment (ftyp + moov)
    const init_segment = try fmp4_muxer.buildInitSegment(allocator, video_track, mux_audio_track_opt);
    defer allocator.free(init_segment);

    http_ctx.writer.writer.writeAll(init_segment) catch {
        http_ctx.has_error = true;
        return;
    };

    // Open file for streaming sample payloads
    const file = try std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only });
    defer file.close(io);

    var file_buf: [65536]u8 = undefined;
    var file_reader = file.reader(io, &file_buf);

    var transfer_buf: [65536]u8 = undefined;
    var raw_audio_buf = std.ArrayList(u8).empty;
    defer raw_audio_buf.deinit(allocator);

    var transcoded_audio_frames = std.ArrayList(transcoder_mod.EncodedAacFrame).empty;
    defer {
        for (transcoded_audio_frames.items) |f| allocator.free(f.data);
        transcoded_audio_frames.deinit(allocator);
    }

    var seq_num: u32 = 1;
    var current_v_idx = seek_align.start_v_idx;
    var current_a_idx = seek_align.start_a_idx;
    const initial_transcoded_audio_offset: u64 = if (needs_audio_transcode and selected_audio_track != null and selected_audio_track.?.timescale > 0) blk: {
        const out_ts: u64 = if (mux_audio_track_opt) |mat| (if (mat.timescale > 0) mat.timescale else 48000) else 48000;
        break :blk @intCast((@as(u128, seek_align.initial_audio_offset_ticks) * out_ts) / selected_audio_track.?.timescale);
    } else 0;
    var running_transcoded_audio_samples: u64 = initial_transcoded_audio_offset;

    // 5. Stream Fragments (One fragment per video GOP)
    while (current_v_idx < video_track.samples.len) {
        if (http_ctx.has_error) break;

        // Determine video GOP end index
        var v_end = current_v_idx + 1;
        while (v_end < video_track.samples.len) {
            if (video_track.samples[v_end].is_sync) break;
            v_end += 1;
        }

        const v_slice = video_track.samples[current_v_idx..v_end];
        const frag_end_pts_sec = if (v_end < video_track.samples.len)
            video_track.samples[v_end].pts_sec
        else
            video_track.samples[v_end - 1].pts_sec + 2.0;

        // Determine matching audio slice
        var a_end = current_a_idx;
        if (selected_audio_track) |at| {
            while (a_end < at.samples.len) {
                if (at.samples[a_end].pts_sec >= frag_end_pts_sec) break;
                a_end += 1;
            }
        }

        const a_slice: []const isobmff.MediaSample = if (selected_audio_track) |at|
            if (a_end > current_a_idx) at.samples[current_a_idx..a_end] else &.{}
        else
            &.{};

        // If audio transcoding, keep audio locked to video presentation timeline on macro-drift
        if (needs_audio_transcode and audio_transcoder != null and video_track.timescale > 0) {
            const current_v_dts = video_track.samples[current_v_idx].dts -| seek_base_video_dts;
            const a_timescale: u64 = if (mux_audio_track_opt) |at| (if (at.timescale > 0) at.timescale else 48000) else 48000;
            const expected_audio_samples = initial_transcoded_audio_offset + (current_v_dts * a_timescale) / video_track.timescale;
            const DRIFT_THRESHOLD_SAMPLES: u64 = 48000; // 1000ms
            if (expected_audio_samples > running_transcoded_audio_samples + DRIFT_THRESHOLD_SAMPLES) {
                const gap_samples = @min(expected_audio_samples - running_transcoded_audio_samples, a_timescale * 10);
                try audio_transcoder.?.encodeSilenceSamples(allocator, @intCast(gap_samples), &transcoded_audio_frames);
            } else if (running_transcoded_audio_samples > expected_audio_samples + DRIFT_THRESHOLD_SAMPLES) {
                audio_transcoder.?.dropSamples(1024);
            }
        }
        if (needs_audio_transcode and a_slice.len > 0) {
            for (a_slice) |s| {
                if (s.size == 0 or s.size > 4 * 1024 * 1024) continue;
                file_reader.seekTo(s.offset) catch {
                    http_ctx.has_error = true;
                    break;
                };
                raw_audio_buf.clearRetainingCapacity();
                try raw_audio_buf.resize(allocator, s.size);
                file_reader.interface.readSliceAll(raw_audio_buf.items) catch {
                    http_ctx.has_error = true;
                    break;
                };
                try audio_transcoder.?.transcodePacket(allocator, raw_audio_buf.items, &transcoded_audio_frames);
            }
        }
        // Flush remaining FIFO and encoder lookahead samples on the final fragment (MED-20)
        if (needs_audio_transcode and audio_transcoder != null and v_end >= video_track.samples.len) {
            try audio_transcoder.?.flush(allocator, &transcoded_audio_frames);
        }

        var dynamic_a_samples = std.ArrayList(isobmff.MediaSample).empty;
        defer dynamic_a_samples.deinit(allocator);

        const out_a_slice: []const isobmff.MediaSample = if (needs_audio_transcode) blk: {
            for (transcoded_audio_frames.items) |f| {
                try dynamic_a_samples.append(allocator, isobmff.MediaSample{
                    .dts_delta = f.sample_count,
                    .dts = 0,
                    .pts = 0,
                    .pts_sec = 0,
                    .offset = 0,
                    .size = @intCast(f.data.len),
                    .is_sync = true,
                    .ctts_offset = 0,
                });
            }
            break :blk dynamic_a_samples.items;
        } else a_slice;

        // Calculate total payload byte sizes
        var total_v_bytes: usize = 0;
        for (v_slice) |s| total_v_bytes += s.size;

        var total_a_bytes: usize = 0;
        for (out_a_slice) |s| total_a_bytes += s.size;

        const base_video_dts = video_track.samples[current_v_idx].dts - seek_base_video_dts;
        const base_audio_dts: u64 = if (needs_audio_transcode)
            running_transcoded_audio_samples
        else if (a_slice.len > 0) blk: {
            const diff: i128 = @as(i128, a_slice[0].dts) - @as(i128, seek_align.seek_base_audio_dts);
            break :blk if (diff > 0) @intCast(diff) else 0;
        } else 0;

        if (needs_audio_transcode) {
            running_transcoded_audio_samples += @as(u64, transcoded_audio_frames.items.len) * 1024;
        }

        // Build and write Fragment Header (moof + mdat header)
        const frag_hdr = try fmp4_muxer.buildFragmentHeader(
            allocator,
            seq_num,
            video_track,
            v_slice,
            base_video_dts,
            mux_audio_track_opt,
            out_a_slice,
            base_audio_dts,
            total_v_bytes,
            total_a_bytes,
        );
        defer allocator.free(frag_hdr);

        http_ctx.writer.writer.writeAll(frag_hdr) catch {
            http_ctx.has_error = true;
            break;
        };

        // Stream Video Samples
        isobmff.streamSamplePayloads(&file_reader, &http_ctx.writer.writer, v_slice, &transfer_buf, &http_ctx.has_error);

        // Stream Audio Samples
        if (!http_ctx.has_error and out_a_slice.len > 0) {
            if (needs_audio_transcode) {
                for (transcoded_audio_frames.items) |f| {
                    http_ctx.writer.writer.writeAll(f.data) catch {
                        http_ctx.has_error = true;
                        break;
                    };
                }
                for (transcoded_audio_frames.items) |f| allocator.free(f.data);
                transcoded_audio_frames.clearRetainingCapacity();
            } else {
                isobmff.streamSamplePayloads(&file_reader, &http_ctx.writer.writer, a_slice, &transfer_buf, &http_ctx.has_error);
            }
        }

        seq_num += 1;
        current_v_idx = v_end;
        current_a_idx = a_end;

        std.Thread.yield() catch {};
    }
}
