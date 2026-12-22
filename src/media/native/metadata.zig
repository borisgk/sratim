const std = @import("std");
const ebml = @import("ebml.zig");
pub const languages = @import("languages.zig");
pub const cues = @import("cues.zig");
pub const codecs = @import("codecs.zig");

const detector = @import("detector.zig");
const subtitles = @import("subtitles.zig");
const isobmff = @import("isobmff.zig");

pub const AudioTrack = struct {
    id: usize,
    label: []const u8,
    codec: []const u8 = "AAC",
};

pub const SubtitleTrack = struct {
    id: usize,
    label: []const u8,
    language: []const u8,
};

pub const MediaInfo = struct {
    duration: f64,
    codec_str: []const u8,
    dynamic_codec_str: ?[]const u8 = null,
    audio_tracks: []AudioTrack,
    subtitle_tracks: []SubtitleTrack,

    pub fn deinit(self: *const MediaInfo, allocator: std.mem.Allocator) void {
        for (self.audio_tracks) |track| {
            allocator.free(track.label);
            allocator.free(track.codec);
        }
        if (self.audio_tracks.len > 0) allocator.free(self.audio_tracks);
        for (self.subtitle_tracks) |track| {
            allocator.free(track.label);
            allocator.free(track.language);
        }
        if (self.subtitle_tracks.len > 0) allocator.free(self.subtitle_tracks);
        if (self.dynamic_codec_str) |s| allocator.free(s);
    }
};

pub const getLanguageName = languages.getLanguageName;

/// Pure Zig keyframe PTS finder for Matroska and MP4 media files.
pub fn getKeyframePts(io: std.Io, file_path: []const u8, start_time: f64) !f64 {
    const file = std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only }) catch return start_time;
    defer file.close(io);

    var probe_buf: [1024]u8 = undefined;
    var file_reader = file.reader(io, &probe_buf);
    var magic_buf: [16]u8 = undefined;
    const bytes_read = file_reader.interface.readSliceShort(&magic_buf) catch 0;

    if (bytes_read >= 8 and isobmff.isMp4Container(magic_buf[0..bytes_read])) {
        // Fast MP4 / MOV keyframe seek: parse only sync tables and timescale
        return isobmff.findMp4KeyframePts(std.heap.smp_allocator, io, file_path, start_time) catch start_time;
    }

    // Matroska container: parse EBML Cues
    return cues.getKeyframePts(io, file_path, start_time);
}

pub const MetadataOptions = struct {
    include_subtitles: bool = true,
    detect_und_subtitles: bool = true,
};

/// Pure Zig extraction of container track metadata, codecs, and duration.
pub fn getMediaInfo(allocator: std.mem.Allocator, io: std.Io, file_path: [:0]const u8) !MediaInfo {
    return getMediaInfoWithOptions(allocator, io, file_path, .{});
}

/// Pure Zig extraction of container track metadata with configurable subtitle scanning options.
/// Opens the media file once and reuses its 64 KB buffered reader across magic detection and header parsing.
pub fn getMediaInfoWithOptions(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    options: MetadataOptions,
) !MediaInfo {
    const file = try std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only });
    defer file.close(io);

    var file_buf: [65536]u8 = undefined;
    var file_reader = file.reader(io, &file_buf);
    var magic_buf: [16]u8 = undefined;
    const bytes_read = file_reader.interface.readSliceShort(&magic_buf) catch 0;
    try file_reader.seekTo(0);

    if (bytes_read >= 8 and isobmff.isMp4Container(magic_buf[0..bytes_read])) {
        return getMp4MediaInfoFromReader(allocator, &file_reader, options);
    }

    return getMatroskaMediaInfoFromReader(allocator, io, file_path, &file_reader.interface, options);
}

fn getMp4MediaInfoFromReader(
    allocator: std.mem.Allocator,
    file_reader: *std.Io.File.Reader,
    options: MetadataOptions,
) !MediaInfo {
    var media = try isobmff.parseMp4MediaFromReader(allocator, file_reader, false);
    defer media.deinit(allocator);

    var duration_sec: f64 = 0.0;
    if (media.video_track) |vt| {
        if (vt.timescale > 0) {
            duration_sec = @as(f64, @floatFromInt(vt.duration)) / @as(f64, @floatFromInt(vt.timescale));
        }
    } else if (media.audio_tracks.len > 0) {
        if (media.audio_tracks[0].timescale > 0) {
            duration_sec = @as(f64, @floatFromInt(media.audio_tracks[0].duration)) / @as(f64, @floatFromInt(media.audio_tracks[0].timescale));
        }
    }

    var codec_res = codecs.CodecResult{ .static_str = "video/mp4; codecs=\"avc1.4d401e, mp4a.40.2\"" };
    if (media.video_track) |vt| {
        if (vt.stsd_raw.len >= 24) {
            const fourcc = vt.stsd_raw[20..24].*;
            codec_res = try codecs.getVideoCodecStringFromFourCC(allocator, fourcc, vt.width, vt.height, vt.stsd_raw);
        }
    }
    errdefer if (codec_res.dynamic_str) |s| allocator.free(s);

    var audio_tracks = std.ArrayList(AudioTrack).empty;
    errdefer {
        for (audio_tracks.items) |track| {
            allocator.free(track.label);
            allocator.free(track.codec);
        }
        audio_tracks.deinit(allocator);
    }

    for (media.audio_tracks, 0..) |at, idx| {
        const lang_name = languages.getLanguageName(at.language[0..3]);
        const label = if (lang_name) |ln|
            try std.fmt.allocPrint(allocator, "Audio Track {d} ({s})", .{ idx + 1, ln })
        else
            try std.fmt.allocPrint(allocator, "Audio Track {d}", .{idx + 1});
        errdefer allocator.free(label);

        var codec_name: []const u8 = "AAC";
        if (at.stsd_raw.len >= 24) {
            const fourcc = at.stsd_raw[20..24];
            codec_name = codecs.getAudioCodecDisplayName(fourcc);
        }
        const codec_dup = try allocator.dupe(u8, codec_name);
        errdefer allocator.free(codec_dup);

        try audio_tracks.append(allocator, .{
            .id = at.stream_idx,
            .label = label,
            .codec = codec_dup,
        });
    }

    var subtitle_tracks = std.ArrayList(SubtitleTrack).empty;
    errdefer {
        for (subtitle_tracks.items) |track| {
            allocator.free(track.label);
            allocator.free(track.language);
        }
        subtitle_tracks.deinit(allocator);
    }

    if (options.include_subtitles) {
        for (media.subtitle_tracks, 0..) |st, idx| {
            const lang_name = languages.getLanguageName(st.language[0..3]);
            const label = if (lang_name) |ln|
                try std.fmt.allocPrint(allocator, "Subtitle Track {d} ({s})", .{ idx + 1, ln })
            else
                try std.fmt.allocPrint(allocator, "Subtitle Track {d}", .{idx + 1});

            const lang_dup = try allocator.dupe(u8, if (lang_name) |ln| ln else st.language[0..3]);

            try subtitle_tracks.append(allocator, .{
                .id = st.stream_idx,
                .label = label,
                .language = lang_dup,
            });
        }
    }

    return MediaInfo{
        .duration = duration_sec,
        .codec_str = codec_res.getStr().?,
        .dynamic_codec_str = codec_res.dynamic_str,
        .audio_tracks = try audio_tracks.toOwnedSlice(allocator),
        .subtitle_tracks = try subtitle_tracks.toOwnedSlice(allocator),
    };
}

fn getMatroskaMediaInfoFromReader(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    r: *std.Io.Reader,
    options: MetadataOptions,
) !MediaInfo {
    const ebml_hdr = (try ebml.readElementHeader(r)) orelse return error.InvalidEbml;
    if (ebml_hdr.id != ebml.ID_EBML) return error.NotMatroska;
    try ebml.skipBytes(r, ebml_hdr.size);

    const seg_hdr = (try ebml.readElementHeader(r)) orelse return error.InvalidEbml;
    if (seg_hdr.id != ebml.ID_SEGMENT) return error.NotMatroska;

    var timestamp_scale: f64 = 1_000_000.0;
    var duration_sec: f64 = 0.0;
    var codec_str: []const u8 = "video/mp4; codecs=\"avc1.4d401e, mp4a.40.2\"";
    var dynamic_codec_str: ?[]const u8 = null;

    var audio_tracks: std.ArrayList(AudioTrack) = .empty;
    var subtitle_tracks: std.ArrayList(SubtitleTrack) = .empty;
    errdefer {
        for (audio_tracks.items) |track| {
            allocator.free(track.label);
            allocator.free(track.codec);
        }
        audio_tracks.deinit(allocator);
        for (subtitle_tracks.items) |track| {
            allocator.free(track.label);
            allocator.free(track.language);
        }
        subtitle_tracks.deinit(allocator);
        if (dynamic_codec_str) |s| allocator.free(s);
    }

    var current_stream_idx: usize = 0;
    var has_found_video_track = false;

    while (true) {
        const elem = (try ebml.readElementHeader(r)) orelse break;

        if (elem.id == ebml.ID_INFO) {
            var info_rem = elem.size;
            while (info_rem > 0) {
                const sub = (try ebml.readChildElementHeader(r, &info_rem)) orelse break;
                if (sub.size != ebml.UNKNOWN_SIZE and sub.size > info_rem) break;

                if (sub.id == ebml.ID_TIMESTAMP_SCALE) {
                    const val = try ebml.readUint(r, sub.size);
                    timestamp_scale = @floatFromInt(val);
                } else if (sub.id == ebml.ID_DURATION) {
                    const dur_raw = try ebml.readFloat(r, sub.size);
                    duration_sec = (dur_raw * timestamp_scale) / 1_000_000_000.0;
                } else {
                    if (sub.size == ebml.UNKNOWN_SIZE) break;
                    try ebml.skipBytes(r, sub.size);
                }
                if (sub.size != ebml.UNKNOWN_SIZE and info_rem != ebml.UNKNOWN_SIZE) info_rem -= sub.size;
            }
        } else if (elem.id == ebml.ID_TRACKS) {
            var tracks_rem = elem.size;
            while (tracks_rem > 0) {
                const sub = (try ebml.readChildElementHeader(r, &tracks_rem)) orelse break;
                if (sub.size != ebml.UNKNOWN_SIZE and sub.size > tracks_rem) break;

                if (sub.id == ebml.ID_TRACK_ENTRY) {
                    var entry_rem = sub.size;
                    var t_type: ?u64 = null;
                    var codec_id_str: ?[]u8 = null;
                    defer if (codec_id_str) |s| allocator.free(s);
                    var codec_private_buf: ?[]u8 = null;
                    defer if (codec_private_buf) |cp| allocator.free(cp);
                    var name_str: ?[]u8 = null;
                    defer if (name_str) |s| allocator.free(s);
                    var lang_str: ?[]u8 = null;
                    defer if (lang_str) |s| allocator.free(s);
                    var flag_forced: u64 = 0;

                    var video_width: u32 = 0;
                    var video_height: u32 = 0;

                    while (entry_rem > 0) {
                        const trk_child = (try ebml.readChildElementHeader(r, &entry_rem)) orelse break;
                        if (trk_child.size != ebml.UNKNOWN_SIZE and trk_child.size > entry_rem) break;

                        if (trk_child.id == ebml.ID_TRACK_TYPE) {
                            t_type = try ebml.readUint(r, trk_child.size);
                        } else if (trk_child.id == ebml.ID_CODEC_ID) {
                            const new_cid = try ebml.readString(allocator, r, trk_child.size);
                            if (codec_id_str) |old| allocator.free(old);
                            codec_id_str = new_cid;
                        } else if (trk_child.id == ebml.ID_CODEC_PRIVATE and trk_child.size > 0 and trk_child.size <= 4096) {
                            const cp = try allocator.alloc(u8, @intCast(trk_child.size));
                            errdefer allocator.free(cp);
                            try r.readSliceAll(cp);
                            if (codec_private_buf) |old| allocator.free(old);
                            codec_private_buf = cp;
                        } else if (trk_child.id == ebml.ID_NAME) {
                            const new_name = try ebml.readString(allocator, r, trk_child.size);
                            if (name_str) |old| allocator.free(old);
                            name_str = new_name;
                        } else if (trk_child.id == ebml.ID_LANGUAGE) {
                            if (lang_str == null) {
                                lang_str = try ebml.readString(allocator, r, trk_child.size);
                            } else {
                                if (trk_child.size == ebml.UNKNOWN_SIZE) break;
                                try ebml.skipBytes(r, trk_child.size);
                            }
                        } else if (trk_child.id == ebml.ID_LANGUAGE_IETF) {
                            const new_lang = try ebml.readString(allocator, r, trk_child.size);
                            if (lang_str) |old| allocator.free(old);
                            lang_str = new_lang;
                        } else if (trk_child.id == ebml.ID_FLAG_FORCED) {
                            flag_forced = try ebml.readUint(r, trk_child.size);
                        } else if (trk_child.id == ebml.ID_VIDEO) {
                            var v_rem = trk_child.size;
                            while (v_rem > 0) {
                                const v_child = (try ebml.readChildElementHeader(r, &v_rem)) orelse break;
                                if (v_child.size != ebml.UNKNOWN_SIZE and v_child.size > v_rem) break;

                                if (v_child.id == ebml.ID_PIXEL_WIDTH) {
                                    video_width = std.math.cast(u32, try ebml.readUint(r, v_child.size)) orelse 0;
                                } else if (v_child.id == ebml.ID_PIXEL_HEIGHT) {
                                    video_height = std.math.cast(u32, try ebml.readUint(r, v_child.size)) orelse 0;
                                } else {
                                    if (v_child.size == ebml.UNKNOWN_SIZE) break;
                                    try ebml.skipBytes(r, v_child.size);
                                }
                                if (v_child.size != ebml.UNKNOWN_SIZE and v_rem != ebml.UNKNOWN_SIZE) v_rem -= v_child.size;
                            }
                        } else {
                            if (trk_child.size == ebml.UNKNOWN_SIZE) break;
                            try ebml.skipBytes(r, trk_child.size);
                        }
                        if (trk_child.size != ebml.UNKNOWN_SIZE and entry_rem != ebml.UNKNOWN_SIZE) entry_rem -= trk_child.size;
                    }

                    if (t_type) |tt| {
                        if (tt == 1 and !has_found_video_track) { // Video
                            has_found_video_track = true;
                            if (codec_id_str) |cid| {
                                const cres = try codecs.getVideoCodecString(allocator, cid, video_width, video_height, codec_private_buf);
                                if (cres.dynamic_str) |dyn| {
                                    if (dynamic_codec_str) |old| allocator.free(old);
                                    dynamic_codec_str = dyn;
                                    codec_str = dyn;
                                } else if (cres.static_str) |st| {
                                    codec_str = st;
                                }
                            }
                        } else if (tt == 2) { // Audio
                            var label: []const u8 = "";
                            var lang: []const u8 = "und";

                            if (lang_str) |l| {
                                const trimmed_l = std.mem.trim(u8, l, " \t\r\n\x00");
                                if (trimmed_l.len > 0 and !std.ascii.eqlIgnoreCase(trimmed_l, "und") and !std.ascii.eqlIgnoreCase(trimmed_l, "undetermined")) {
                                    lang = trimmed_l;
                                }
                            }

                            if (name_str) |n| {
                                const trimmed_n = std.mem.trim(u8, n, " \t\r\n\x00");
                                if (trimmed_n.len > 0 and !std.ascii.eqlIgnoreCase(trimmed_n, "und") and !std.ascii.eqlIgnoreCase(trimmed_n, "undetermined")) {
                                    label = trimmed_n;
                                }
                            }

                            var free_label = false;
                            if (label.len == 0) {
                                if (!std.ascii.eqlIgnoreCase(lang, "und")) {
                                    label = getLanguageName(lang) orelse lang;
                                } else {
                                    label = try std.fmt.allocPrint(allocator, "Audio Track {d}", .{audio_tracks.items.len + 1});
                                    free_label = true;
                                }
                            }
                            defer if (free_label) allocator.free(label);

                            const label_dup = try allocator.dupe(u8, label);
                            errdefer allocator.free(label_dup);

                            var codec_name: []const u8 = "AAC";
                            if (codec_id_str) |cid| {
                                codec_name = codecs.getAudioCodecDisplayName(cid);
                            }
                            const codec_dup = try allocator.dupe(u8, codec_name);
                            errdefer allocator.free(codec_dup);

                            try audio_tracks.append(allocator, .{
                                .id = current_stream_idx,
                                .label = label_dup,
                                .codec = codec_dup,
                            });
                        } else if (tt == 17 and options.include_subtitles) { // Subtitle
                            var is_bitmap = false;
                            if (codec_id_str) |cid| {
                                if (std.mem.indexOf(u8, cid, "PGS") != null or
                                    std.mem.indexOf(u8, cid, "VOBSUB") != null or
                                    std.mem.indexOf(u8, cid, "DVBSUB") != null)
                                {
                                    is_bitmap = true;
                                }
                            }

                            if (!is_bitmap) {
                                var label: []const u8 = "";
                                var lang: []const u8 = "und";

                                if (lang_str) |l| {
                                    const trimmed_l = std.mem.trim(u8, l, " \t\r\n\x00");
                                    if (trimmed_l.len > 0 and !std.ascii.eqlIgnoreCase(trimmed_l, "und") and !std.ascii.eqlIgnoreCase(trimmed_l, "undetermined")) {
                                        lang = trimmed_l;
                                    }
                                }

                                if (name_str) |n| {
                                    const trimmed_n = std.mem.trim(u8, n, " \t\r\n\x00");
                                    if (trimmed_n.len > 0 and !std.ascii.eqlIgnoreCase(trimmed_n, "und") and !std.ascii.eqlIgnoreCase(trimmed_n, "undetermined")) {
                                        label = trimmed_n;
                                    }
                                }

                                // If language is undetermined and no custom label, attempt automated detection from subtitle text
                                if (options.detect_und_subtitles and std.ascii.eqlIgnoreCase(lang, "und") and label.len == 0) {
                                    const sample_opt = subtitles.peekSubtitleSample(allocator, io, file_path, current_stream_idx) catch null;
                                    if (sample_opt) |sample| {
                                        defer allocator.free(sample);
                                        if (detector.detectLanguage(sample)) |dl| {
                                            lang = dl.code;
                                            label = dl.name;
                                        }
                                    }
                                }

                                var free_label = false;
                                if (label.len == 0) {
                                    if (!std.ascii.eqlIgnoreCase(lang, "und")) {
                                        label = getLanguageName(lang) orelse lang;
                                    } else {
                                        label = try std.fmt.allocPrint(allocator, "Subtitle Track {d}", .{subtitle_tracks.items.len + 1});
                                        free_label = true;
                                    }
                                }
                                defer if (free_label) allocator.free(label);

                                const is_forced = (flag_forced != 0) or (std.ascii.findIgnoreCase(label, "forced") != null);
                                var final_label: []const u8 = label;
                                var free_final = false;

                                if (is_forced and std.ascii.findIgnoreCase(label, "forced") == null) {
                                    final_label = try std.fmt.allocPrint(allocator, "{s} (Forced)", .{label});
                                    free_final = true;
                                }
                                defer if (free_final) allocator.free(final_label);

                                const label_dup = try allocator.dupe(u8, final_label);
                                errdefer allocator.free(label_dup);
                                const lang_dup = try allocator.dupe(u8, lang);
                                errdefer allocator.free(lang_dup);
                                try subtitle_tracks.append(allocator, .{ .id = current_stream_idx, .label = label_dup, .language = lang_dup });
                            }
                        }
                        current_stream_idx += 1;
                    }
                } else {
                    try ebml.skipBytes(r, sub.size);
                }
                if (sub.size != ebml.UNKNOWN_SIZE) tracks_rem -= sub.size;
            }
        } else if (elem.id == ebml.ID_CLUSTER) {
            // Found tracks and info; no need to scan all clusters for metadata
            break;
        } else {
            if (elem.size != ebml.UNKNOWN_SIZE) {
                try ebml.skipBytes(r, elem.size);
            }
        }
    }

    return MediaInfo{
        .duration = duration_sec,
        .codec_str = codec_str,
        .dynamic_codec_str = dynamic_codec_str,
        .audio_tracks = try audio_tracks.toOwnedSlice(allocator),
        .subtitle_tracks = try subtitle_tracks.toOwnedSlice(allocator),
    };
}
