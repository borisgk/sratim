const std = @import("std");
const ebml = @import("../ebml.zig");
const vtt = @import("vtt.zig");

const MAX_RAW_SUBTITLE_BLOCK_BYTES: usize = 1024 * 1024;
const MAX_DECOMPRESSED_BLOCK_BYTES: usize = 1024 * 1024;
const MAX_COMP_SETTINGS_BYTES: usize = 64 * 1024;
const MAX_CONTENT_ENCODINGS: usize = 8;

const ContentEncoding = struct {
    order: u64 = 0,
    declaration_idx: usize = 0,
    algo: u64 = 0, // 0 = zlib, 3 = header stripping
    settings: ?[]u8 = null,
};

const TrackContentEncodings = struct {
    items: std.ArrayList(ContentEncoding) = .empty,
    has_unsupported: bool = false,

    pub fn deinit(self: *TrackContentEncodings, allocator: std.mem.Allocator) void {
        for (self.items.items) |enc| {
            if (enc.settings) |s| allocator.free(s);
        }
        self.items.deinit(allocator);
    }

    pub fn usesZlib(self: *const TrackContentEncodings) bool {
        for (self.items.items) |enc| {
            if (enc.algo == 0) return true;
        }
        return false;
    }
};

const DecodedPayload = struct {
    data: []const u8,
    owned: bool,

    pub fn deinit(self: DecodedPayload, allocator: std.mem.Allocator) void {
        if (self.owned) allocator.free(self.data);
    }
};

const MkvTrackScan = struct {
    timestamp_scale: f64 = 1_000_000.0, // Default 1ms = 1,000,000 ns
    target_track_num: ?u64 = null,
    first_cluster_elem: ?ebml.ElementHeader = null,
    encodings: TrackContentEncodings = .{},

    fn deinit(self: *MkvTrackScan, allocator: std.mem.Allocator) void {
        self.encodings.deinit(allocator);
    }
};

fn parseTrackContentEncodings(
    allocator: std.mem.Allocator,
    r: *std.Io.Reader,
    elem_size: u64,
) !TrackContentEncodings {
    var result: TrackContentEncodings = .{};
    errdefer result.deinit(allocator);

    if (elem_size == ebml.UNKNOWN_SIZE) {
        result.has_unsupported = true;
        return result;
    }

    var ce_rem = elem_size;
    var decl_idx: usize = 0;

    while (ce_rem > 0) {
        const sub = (try ebml.readChildElementHeader(r, &ce_rem)) orelse break;
        if (sub.size != ebml.UNKNOWN_SIZE and sub.size > ce_rem) break;

        if (sub.id == ebml.ID_CONTENT_ENCODING) {
            if (sub.size == ebml.UNKNOWN_SIZE) {
                result.has_unsupported = true;
                break;
            }

            var enc_rem = sub.size;
            var order: u64 = 0;
            var scope: u64 = 1; // RFC 9559 default: frame contents
            var encoding_type: u64 = 0; // RFC 9559 default: compression
            var comp_algo: u64 = 0; // RFC 9559 default: zlib
            var comp_settings: ?[]u8 = null;
            var settings_too_large = false;
            var unsupported_child_size = false;
            errdefer if (comp_settings) |cs| allocator.free(cs);

            while (enc_rem > 0) {
                const child = (try ebml.readChildElementHeader(r, &enc_rem)) orelse break;
                if (child.size != ebml.UNKNOWN_SIZE and child.size > enc_rem) break;

                if (child.id == ebml.ID_CONTENT_ENCODING_ORDER) {
                    order = try ebml.readUint(r, child.size);
                } else if (child.id == ebml.ID_CONTENT_ENCODING_SCOPE) {
                    scope = try ebml.readUint(r, child.size);
                } else if (child.id == ebml.ID_CONTENT_ENCODING_TYPE) {
                    encoding_type = try ebml.readUint(r, child.size);
                } else if (child.id == ebml.ID_CONTENT_COMPRESSION) {
                    if (child.size == ebml.UNKNOWN_SIZE) {
                        unsupported_child_size = true;
                        break;
                    }
                    var comp_rem = child.size;
                    while (comp_rem > 0) {
                        const comp_child = (try ebml.readChildElementHeader(r, &comp_rem)) orelse break;
                        if (comp_child.size != ebml.UNKNOWN_SIZE and comp_child.size > comp_rem) break;

                        if (comp_child.id == ebml.ID_CONTENT_COMP_ALGO) {
                            comp_algo = try ebml.readUint(r, comp_child.size);
                        } else if (comp_child.id == ebml.ID_CONTENT_COMP_SETTINGS) {
                            if (comp_child.size == ebml.UNKNOWN_SIZE) {
                                unsupported_child_size = true;
                                break;
                            }
                            if (comp_child.size > MAX_COMP_SETTINGS_BYTES) {
                                try ebml.skipBytes(r, comp_child.size);
                                settings_too_large = true;
                            } else {
                                if (comp_settings) |old| {
                                    allocator.free(old);
                                    comp_settings = null;
                                }
                                const buf = try allocator.alloc(u8, @intCast(comp_child.size));
                                errdefer allocator.free(buf);
                                try r.readSliceAll(buf);
                                comp_settings = buf;
                            }
                        } else {
                            if (comp_child.size == ebml.UNKNOWN_SIZE) {
                                unsupported_child_size = true;
                                break;
                            }
                            try ebml.skipBytes(r, comp_child.size);
                        }
                        if (comp_child.size != ebml.UNKNOWN_SIZE and comp_rem != ebml.UNKNOWN_SIZE) comp_rem -= comp_child.size;
                    }
                } else {
                    if (child.size == ebml.UNKNOWN_SIZE) {
                        unsupported_child_size = true;
                        break;
                    }
                    try ebml.skipBytes(r, child.size);
                }
                if (child.size != ebml.UNKNOWN_SIZE and enc_rem != ebml.UNKNOWN_SIZE) enc_rem -= child.size;
            }

            if (unsupported_child_size) {
                if (comp_settings) |cs| {
                    allocator.free(cs);
                    comp_settings = null;
                }
                result.has_unsupported = true;
                break;
            }

            if ((scope & 1) == 0) {
                // Scope does not include frame contents (e.g. CodecPrivate-only).
                if (comp_settings) |cs| {
                    allocator.free(cs);
                    comp_settings = null;
                }
            } else if (encoding_type != 0 or settings_too_large or (comp_algo != 0 and comp_algo != 3) or result.items.items.len >= MAX_CONTENT_ENCODINGS) {
                if (comp_settings) |cs| {
                    allocator.free(cs);
                    comp_settings = null;
                }
                result.has_unsupported = true;
            } else {
                var owned_settings: ?[]u8 = null;
                if (comp_algo == 3) {
                    owned_settings = comp_settings;
                    comp_settings = null;
                } else if (comp_settings) |cs| {
                    allocator.free(cs);
                    comp_settings = null;
                }
                errdefer if (owned_settings) |cs| allocator.free(cs);

                try result.items.append(allocator, .{
                    .order = order,
                    .declaration_idx = decl_idx,
                    .algo = comp_algo,
                    .settings = owned_settings,
                });
                decl_idx += 1;
            }
        } else {
            if (sub.size == ebml.UNKNOWN_SIZE) break;
            try ebml.skipBytes(r, sub.size);
        }
        if (sub.size != ebml.UNKNOWN_SIZE and ce_rem != ebml.UNKNOWN_SIZE) ce_rem -= sub.size;
    }

    // Decode in descending ContentEncodingOrder (reversing the muxer's encoding pipeline).
    std.mem.sort(ContentEncoding, result.items.items, {}, struct {
        fn lessThan(_: void, lhs: ContentEncoding, rhs: ContentEncoding) bool {
            if (lhs.order != rhs.order) return lhs.order > rhs.order;
            return lhs.declaration_idx > rhs.declaration_idx;
        }
    }.lessThan);

    return result;
}

fn scanMkvSubtitleTrack(
    allocator: std.mem.Allocator,
    r: *std.Io.Reader,
    target_stream_idx: usize,
) !MkvTrackScan {
    const ebml_hdr = (try ebml.readElementHeader(r)) orelse return error.InvalidEbml;
    if (ebml_hdr.id != ebml.ID_EBML) return error.NotMatroska;
    try ebml.skipBytes(r, ebml_hdr.size);

    const seg_hdr = (try ebml.readElementHeader(r)) orelse return error.InvalidEbml;
    if (seg_hdr.id != ebml.ID_SEGMENT) return error.NotMatroska;

    var scan: MkvTrackScan = .{};
    errdefer scan.deinit(allocator);

    var current_stream_idx: usize = 0;

    while (true) {
        const elem = (try ebml.readElementHeader(r)) orelse break;

        if (elem.id == ebml.ID_INFO) {
            var info_rem = elem.size;
            while (info_rem > 0) {
                const sub = (try ebml.readChildElementHeader(r, &info_rem)) orelse break;
                if (sub.size != ebml.UNKNOWN_SIZE and sub.size > info_rem) break;

                if (sub.id == ebml.ID_TIMESTAMP_SCALE) {
                    const val = try ebml.readUint(r, sub.size);
                    scan.timestamp_scale = @floatFromInt(val);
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
                    var t_num: ?u64 = null;
                    var t_type: ?u64 = null;
                    var entry_encodings: TrackContentEncodings = .{};
                    defer entry_encodings.deinit(allocator);

                    while (entry_rem > 0) {
                        const trk_child = (try ebml.readChildElementHeader(r, &entry_rem)) orelse break;
                        if (trk_child.size != ebml.UNKNOWN_SIZE and trk_child.size > entry_rem) break;

                        if (trk_child.id == ebml.ID_TRACK_NUMBER) {
                            t_num = try ebml.readUint(r, trk_child.size);
                        } else if (trk_child.id == ebml.ID_TRACK_TYPE) {
                            t_type = try ebml.readUint(r, trk_child.size);
                        } else if (trk_child.id == ebml.ID_CONTENT_ENCODINGS) {
                            entry_encodings.deinit(allocator);
                            entry_encodings = try parseTrackContentEncodings(allocator, r, trk_child.size);
                        } else {
                            if (trk_child.size == ebml.UNKNOWN_SIZE) break;
                            try ebml.skipBytes(r, trk_child.size);
                        }
                        if (trk_child.size != ebml.UNKNOWN_SIZE and entry_rem != ebml.UNKNOWN_SIZE) entry_rem -= trk_child.size;
                    }

                    if (t_type) |tt| {
                        if (current_stream_idx == target_stream_idx and tt == 17) { // 17 = Subtitle
                            if (t_num) |num| {
                                scan.target_track_num = num;
                                scan.encodings.deinit(allocator);
                                scan.encodings = entry_encodings;
                                entry_encodings = .{};
                            }
                        }
                        current_stream_idx += 1;
                    }
                } else {
                    if (sub.size == ebml.UNKNOWN_SIZE) break;
                    try ebml.skipBytes(r, sub.size);
                }
                if (sub.size != ebml.UNKNOWN_SIZE and tracks_rem != ebml.UNKNOWN_SIZE) tracks_rem -= sub.size;
            }
        } else if (elem.id == ebml.ID_CLUSTER) {
            if (scan.first_cluster_elem == null) {
                scan.first_cluster_elem = elem;
            }
            break;
        } else {
            if (elem.size != ebml.UNKNOWN_SIZE) {
                try ebml.skipBytes(r, elem.size);
            }
        }
    }

    return scan;
}

fn decodeSubtitlePayload(
    allocator: std.mem.Allocator,
    raw_payload: []const u8,
    encodings: *const TrackContentEncodings,
    flate_window: ?[]u8,
) !DecodedPayload {
    if (encodings.items.items.len == 0) {
        return .{ .data = raw_payload, .owned = false };
    }

    var current: []const u8 = raw_payload;
    var current_owned = false;
    errdefer if (current_owned) allocator.free(current);

    for (encodings.items.items) |enc| {
        if (enc.algo == 3) {
            const prefix = enc.settings orelse &[_]u8{};
            if (prefix.len > MAX_DECOMPRESSED_BLOCK_BYTES or current.len > MAX_DECOMPRESSED_BLOCK_BYTES - prefix.len) {
                return error.DecompressedBlockTooLarge;
            }
            const next = try allocator.alloc(u8, prefix.len + current.len);
            if (prefix.len > 0) @memcpy(next[0..prefix.len], prefix);
            if (current.len > 0) @memcpy(next[prefix.len..], current);
            if (current_owned) allocator.free(current);
            current = next;
            current_owned = true;
        } else if (enc.algo == 0) {
            const win = flate_window orelse return error.InvalidCompressedData;
            var in_reader: std.Io.Reader = .fixed(current);
            var decomp = std.compress.flate.Decompress.init(&in_reader, .zlib, win);
            const next = decomp.reader.allocRemaining(allocator, .limited(MAX_DECOMPRESSED_BLOCK_BYTES)) catch |err| switch (err) {
                error.StreamTooLong => return error.DecompressedBlockTooLarge,
                error.ReadFailed => return decomp.err orelse error.InvalidCompressedData,
                error.OutOfMemory => return error.OutOfMemory,
            };
            if (current_owned) allocator.free(current);
            current = next;
            current_owned = true;
        } else {
            return error.UnsupportedContentEncoding;
        }
    }

    return .{ .data = current, .owned = current_owned };
}

/// Peeks a small sample of text from an MKV subtitle stream for language detection.
pub fn peekMkvSubtitleSample(
    allocator: std.mem.Allocator,
    io: std.Io,
    file_path: [:0]const u8,
    target_stream_idx: usize,
) !?[]u8 {
    const file = try std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only });
    defer file.close(io);

    var file_buf: [65536]u8 = undefined;
    var file_reader = file.reader(io, &file_buf);
    const r = &file_reader.interface;

    var scan = scanMkvSubtitleTrack(allocator, r, target_stream_idx) catch |err| switch (err) {
        error.InvalidEbml, error.NotMatroska => return null,
        else => return err,
    };
    defer scan.deinit(allocator);

    if (scan.target_track_num == null or scan.first_cluster_elem == null or scan.encodings.has_unsupported) {
        return null;
    }

    const flate_window: ?[]u8 = if (scan.encodings.usesZlib())
        try allocator.alloc(u8, std.compress.flate.max_window_len)
    else
        null;
    defer if (flate_window) |w| allocator.free(w);

    var sample_buf = std.ArrayList(u8).empty;
    defer sample_buf.deinit(allocator);

    var cues_collected: usize = 0;

    var text_buf = std.ArrayList(u8).empty;
    defer text_buf.deinit(allocator);

    // Bound peek scanning so sparse "und" subtitle tracks don't scan multi-GB files to EOF (MED-25)
    const start_peek_pos = file_reader.logicalPos();
    const max_peek_bytes: u64 = 16 * 1024 * 1024;
    var elements_scanned: usize = 0;

    while (elements_scanned < 20_000 and file_reader.logicalPos() -| start_peek_pos < max_peek_bytes) {
        elements_scanned += 1;
        const sub = (ebml.readElementHeader(r) catch break) orelse break;

        if (sub.id == ebml.ID_CLUSTER or sub.id == ebml.ID_SEGMENT) {
            continue;
        } else if (sub.id == ebml.ID_SIMPLE_BLOCK or sub.id == ebml.ID_BLOCK) {
            if (sub.size < 4 or sub.size > MAX_RAW_SUBTITLE_BLOCK_BYTES) {
                if (sub.size != ebml.UNKNOWN_SIZE) try ebml.skipBytes(r, sub.size);
                continue;
            }

            const peek_len: usize = @intCast(@min(sub.size, 16));
            var header_buf: [16]u8 = undefined;
            try r.readSliceAll(header_buf[0..peek_len]);

            const track_res = ebml.decodeVint(header_buf[0..peek_len]) catch {
                if (sub.size > peek_len) try ebml.skipBytes(r, sub.size - peek_len);
                continue;
            };

            if (track_res.value != scan.target_track_num.?) {
                if (sub.size > peek_len) try ebml.skipBytes(r, sub.size - peek_len);
                continue;
            }

            const hdr_len = track_res.len + 3;
            if (sub.size < hdr_len) {
                if (sub.size > peek_len) try ebml.skipBytes(r, sub.size - peek_len);
                continue;
            }

            const payload_len: usize = @intCast(sub.size - hdr_len);
            const payload = try allocator.alloc(u8, payload_len);
            defer allocator.free(payload);

            const already_in_hdr = if (peek_len > hdr_len) peek_len - hdr_len else 0;
            if (already_in_hdr > 0) {
                @memcpy(payload[0..already_in_hdr], header_buf[hdr_len..peek_len]);
            }
            const rem_to_read = payload_len - already_in_hdr;
            if (rem_to_read > 0) {
                try r.readSliceAll(payload[already_in_hdr..]);
            }

            const decoded = decodeSubtitlePayload(allocator, payload, &scan.encodings, flate_window) catch |err| switch (err) {
                error.DecompressedBlockTooLarge, error.OutOfMemory => return err,
                else => continue,
            };
            defer decoded.deinit(allocator);

            text_buf.clearRetainingCapacity();
            try vtt.cleanAssText(&text_buf, allocator, decoded.data);
            const trimmed = std.mem.trim(u8, text_buf.items, " \t\r\n");
            if (trimmed.len > 0) {
                if (sample_buf.items.len > 0) try sample_buf.append(allocator, ' ');
                try sample_buf.appendSlice(allocator, trimmed);
                cues_collected += 1;
                if (cues_collected >= 3 or sample_buf.items.len >= 300) {
                    return try sample_buf.toOwnedSlice(allocator);
                }
            }
        } else if (sub.id == ebml.ID_BLOCK_GROUP) {
            var bg_rem: u64 = sub.size;
            var block_payload: ?[]u8 = null;
            defer if (block_payload) |bp| allocator.free(bp);

            while (bg_rem > 0) {
                const bg_child = (ebml.readChildElementHeader(r, &bg_rem) catch break) orelse break;
                if (bg_child.size == ebml.UNKNOWN_SIZE or (bg_rem != ebml.UNKNOWN_SIZE and bg_child.size > bg_rem)) break;

                if (bg_child.id == ebml.ID_BLOCK) {
                    if (bg_child.size < 4 or bg_child.size > MAX_RAW_SUBTITLE_BLOCK_BYTES) {
                        try ebml.skipBytes(r, bg_child.size);
                        if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                        continue;
                    }

                    const peek_len: usize = @intCast(@min(bg_child.size, 16));
                    var header_buf: [16]u8 = undefined;
                    try r.readSliceAll(header_buf[0..peek_len]);

                    const track_res = ebml.decodeVint(header_buf[0..peek_len]) catch {
                        try ebml.skipBytes(r, bg_child.size - peek_len);
                        if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                        continue;
                    };
                    if (track_res.value == scan.target_track_num.?) {
                        const hdr_len = track_res.len + 3;
                        if (bg_child.size >= hdr_len) {
                            const payload_len: usize = @intCast(bg_child.size - hdr_len);
                            const p_buf = try allocator.alloc(u8, payload_len);
                            errdefer allocator.free(p_buf);

                            const already_in_hdr = if (peek_len > hdr_len) peek_len - hdr_len else 0;
                            if (already_in_hdr > 0) {
                                @memcpy(p_buf[0..already_in_hdr], header_buf[hdr_len..peek_len]);
                            }
                            const rem_to_read = payload_len - already_in_hdr;
                            if (rem_to_read > 0) {
                                try r.readSliceAll(p_buf[already_in_hdr..]);
                            }
                            if (block_payload) |old| allocator.free(old);
                            block_payload = p_buf;
                        } else {
                            try ebml.skipBytes(r, bg_child.size - peek_len);
                        }
                    } else {
                        try ebml.skipBytes(r, bg_child.size - peek_len);
                    }
                    if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                } else {
                    try ebml.skipBytes(r, bg_child.size);
                    if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                }
            }

            if (block_payload) |bp| {
                const decoded = decodeSubtitlePayload(allocator, bp, &scan.encodings, flate_window) catch |err| switch (err) {
                    error.DecompressedBlockTooLarge, error.OutOfMemory => return err,
                    else => continue,
                };
                defer decoded.deinit(allocator);

                text_buf.clearRetainingCapacity();
                try vtt.cleanAssText(&text_buf, allocator, decoded.data);
                const trimmed = std.mem.trim(u8, text_buf.items, " \t\r\n");
                if (trimmed.len > 0) {
                    if (sample_buf.items.len > 0) try sample_buf.append(allocator, ' ');
                    try sample_buf.appendSlice(allocator, trimmed);
                    cues_collected += 1;
                    if (cues_collected >= 3 or sample_buf.items.len >= 300) {
                        return try sample_buf.toOwnedSlice(allocator);
                    }
                }
            }
        } else {
            if (sub.size != ebml.UNKNOWN_SIZE) {
                try ebml.skipBytes(r, sub.size);
            }
        }
    }

    if (sample_buf.items.len > 0) {
        return try sample_buf.toOwnedSlice(allocator);
    }
    return null;
}

/// Pure Zig extraction of embedded subtitles from an MKV file directly to a WebVTT writer.
pub fn extractMkvSubtitlesVtt(
    allocator: std.mem.Allocator,
    io: std.Io,
    writer: anytype,
    file_path: [:0]const u8,
    target_stream_idx: usize,
    start_offset: f64,
) !void {
    const file = try std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only });
    defer file.close(io);

    var file_buf: [65536]u8 = undefined;
    var file_reader = file.reader(io, &file_buf);
    const r = &file_reader.interface;

    var scan = try scanMkvSubtitleTrack(allocator, r, target_stream_idx);
    defer scan.deinit(allocator);

    if (scan.target_track_num == null or scan.first_cluster_elem == null) {
        return error.NoSubtitleStreamsFound;
    }

    if (scan.encodings.has_unsupported) {
        return error.UnsupportedContentEncoding;
    }

    const flate_window: ?[]u8 = if (scan.encodings.usesZlib())
        try allocator.alloc(u8, std.compress.flate.max_window_len)
    else
        null;
    defer if (flate_window) |w| allocator.free(w);

    // Output standard WEBVTT header once before extracting cues
    try writer.writeAll("WEBVTT\n\n");
    try parseClusters(
        allocator,
        r,
        scan.first_cluster_elem.?,
        scan.timestamp_scale,
        scan.target_track_num.?,
        &scan.encodings,
        flate_window,
        start_offset,
        writer,
    );
}

fn parseClusters(
    allocator: std.mem.Allocator,
    r: *std.Io.Reader,
    first_cluster_elem: ebml.ElementHeader,
    timestamp_scale: f64,
    target_track_num: u64,
    encodings: *const TrackContentEncodings,
    flate_window: ?[]u8,
    start_offset: f64,
    writer: anytype,
) !void {
    _ = first_cluster_elem;
    const time_multiplier = timestamp_scale / 1_000_000_000.0;

    var text_buf = std.ArrayList(u8).empty;
    defer text_buf.deinit(allocator);

    var cluster_timestamp_raw: u64 = 0;

    while (true) {
        const sub = (ebml.readElementHeader(r) catch break) orelse break;

        if (sub.id == ebml.ID_CLUSTER or sub.id == ebml.ID_SEGMENT) {
            continue;
        } else if (sub.id == ebml.ID_CLUSTER_TIMESTAMP) {
            cluster_timestamp_raw = (ebml.readUint(r, sub.size) catch 0);
        } else if (sub.id == ebml.ID_SIMPLE_BLOCK or sub.id == ebml.ID_BLOCK) {
            if (sub.size < 4 or sub.size > MAX_RAW_SUBTITLE_BLOCK_BYTES) {
                if (sub.size != ebml.UNKNOWN_SIZE) try ebml.skipBytes(r, sub.size);
                continue;
            }

            const peek_len: usize = @intCast(@min(sub.size, 16));
            var header_buf: [16]u8 = undefined;
            try r.readSliceAll(header_buf[0..peek_len]);

            const track_res = ebml.decodeVint(header_buf[0..peek_len]) catch {
                if (sub.size > peek_len) try ebml.skipBytes(r, sub.size - peek_len);
                continue;
            };

            if (track_res.value != target_track_num) {
                if (sub.size > peek_len) try ebml.skipBytes(r, sub.size - peek_len);
                continue;
            }

            // Target subtitle track
            const hdr_len = track_res.len + 3; // VINT + 2 bytes timecode + 1 byte flags
            if (sub.size < hdr_len) {
                if (sub.size > peek_len) try ebml.skipBytes(r, sub.size - peek_len);
                continue;
            }

            const rel_timecode = std.mem.readInt(i16, header_buf[track_res.len..][0..2], .big);
            const payload_len: usize = @intCast(sub.size - hdr_len);

            const payload: []u8 = try allocator.alloc(u8, payload_len);
            defer allocator.free(payload);

            const already_in_hdr = if (peek_len > hdr_len) peek_len - hdr_len else 0;
            if (already_in_hdr > 0) {
                @memcpy(payload[0..already_in_hdr], header_buf[hdr_len..peek_len]);
            }
            const rem_to_read = payload_len - already_in_hdr;
            if (rem_to_read > 0) {
                try r.readSliceAll(payload[already_in_hdr..]);
            }

            const cue_start_sec = (@as(f64, @floatFromInt(cluster_timestamp_raw)) + @as(f64, @floatFromInt(rel_timecode))) * time_multiplier;
            const cue_end_sec = cue_start_sec + 3.0; // Default 3 sec for SimpleBlock

            if (cue_end_sec >= start_offset) {
                const decoded = decodeSubtitlePayload(allocator, payload, encodings, flate_window) catch |err| switch (err) {
                    error.DecompressedBlockTooLarge, error.OutOfMemory => return err,
                    else => continue,
                };
                defer decoded.deinit(allocator);

                text_buf.clearRetainingCapacity();
                try vtt.cleanAssText(&text_buf, allocator, decoded.data);
                const trimmed = std.mem.trim(u8, text_buf.items, " \t\r\n");
                if (trimmed.len > 0) {
                    try vtt.formatVttTime(writer, cue_start_sec);
                    try writer.writeAll(" --> ");
                    try vtt.formatVttTime(writer, cue_end_sec);
                    try writer.writeAll("\n");
                    try writer.writeAll(trimmed);
                    try writer.writeAll("\n\n");
                }
            }
        } else if (sub.id == ebml.ID_BLOCK_GROUP) {
            var bg_rem: u64 = sub.size;
            var block_payload: ?[]u8 = null;
            defer if (block_payload) |bp| allocator.free(bp);

            var bg_track_num: ?u64 = null;
            var bg_rel_timecode: i16 = 0;
            var bg_duration_raw: ?u64 = null;

            while (bg_rem > 0) {
                const bg_child = (ebml.readChildElementHeader(r, &bg_rem) catch break) orelse break;
                if (bg_child.size == ebml.UNKNOWN_SIZE or (bg_rem != ebml.UNKNOWN_SIZE and bg_child.size > bg_rem)) break;

                if (bg_child.id == ebml.ID_BLOCK) {
                    if (bg_child.size < 4 or bg_child.size > MAX_RAW_SUBTITLE_BLOCK_BYTES) {
                        try ebml.skipBytes(r, bg_child.size);
                        if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                        continue;
                    }

                    const peek_len: usize = @intCast(@min(bg_child.size, 16));
                    var header_buf: [16]u8 = undefined;
                    try r.readSliceAll(header_buf[0..peek_len]);

                    const track_res = ebml.decodeVint(header_buf[0..peek_len]) catch {
                        try ebml.skipBytes(r, bg_child.size - peek_len);
                        if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                        continue;
                    };
                    bg_track_num = track_res.value;
                    if (track_res.value == target_track_num) {
                        const hdr_len = track_res.len + 3;
                        if (bg_child.size >= hdr_len) {
                            bg_rel_timecode = std.mem.readInt(i16, header_buf[track_res.len..][0..2], .big);
                            const payload_len: usize = @intCast(bg_child.size - hdr_len);
                            const p_buf = try allocator.alloc(u8, payload_len);
                            errdefer allocator.free(p_buf);

                            const already_in_hdr = if (peek_len > hdr_len) peek_len - hdr_len else 0;
                            if (already_in_hdr > 0) {
                                @memcpy(p_buf[0..already_in_hdr], header_buf[hdr_len..peek_len]);
                            }
                            const rem_to_read = payload_len - already_in_hdr;
                            if (rem_to_read > 0) {
                                try r.readSliceAll(p_buf[already_in_hdr..]);
                            }
                            if (block_payload) |old| allocator.free(old);
                            block_payload = p_buf;
                        } else {
                            try ebml.skipBytes(r, bg_child.size - peek_len);
                        }
                    } else {
                        try ebml.skipBytes(r, bg_child.size - peek_len);
                    }
                    if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                } else if (bg_child.id == ebml.ID_BLOCK_DURATION) {
                    bg_duration_raw = try ebml.readUint(r, bg_child.size);
                    if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                } else {
                    try ebml.skipBytes(r, bg_child.size);
                    if (bg_rem != ebml.UNKNOWN_SIZE) bg_rem -= bg_child.size;
                }
            }

            if (bg_track_num == target_track_num and block_payload != null) {
                const cue_start_sec = (@as(f64, @floatFromInt(cluster_timestamp_raw)) + @as(f64, @floatFromInt(bg_rel_timecode))) * time_multiplier;
                const cue_duration_sec = if (bg_duration_raw) |d| @as(f64, @floatFromInt(d)) * time_multiplier else 3.0;
                const cue_end_sec = cue_start_sec + @max(0.5, cue_duration_sec);

                if (cue_end_sec >= start_offset) {
                    const decoded = decodeSubtitlePayload(allocator, block_payload.?, encodings, flate_window) catch |err| switch (err) {
                        error.DecompressedBlockTooLarge, error.OutOfMemory => return err,
                        else => continue,
                    };
                    defer decoded.deinit(allocator);

                    text_buf.clearRetainingCapacity();
                    try vtt.cleanAssText(&text_buf, allocator, decoded.data);
                    const trimmed = std.mem.trim(u8, text_buf.items, " \t\r\n");
                    if (trimmed.len > 0) {
                        try vtt.formatVttTime(writer, cue_start_sec);
                        try writer.writeAll(" --> ");
                        try vtt.formatVttTime(writer, cue_end_sec);
                        try writer.writeAll("\n");
                        try writer.writeAll(trimmed);
                        try writer.writeAll("\n\n");
                    }
                }
            }
        } else {
            if (sub.size != ebml.UNKNOWN_SIZE) {
                try ebml.skipBytes(r, sub.size);
            }
        }
    }
}
