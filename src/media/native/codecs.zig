const std = @import("std");

pub const CodecResult = struct {
    static_str: ?[]const u8 = null,
    dynamic_str: ?[]const u8 = null,

    pub fn getStr(self: CodecResult) ?[]const u8 {
        return self.dynamic_str orelse self.static_str;
    }
};

pub const Av1CodecConfig = struct {
    seq_profile: u3,
    seq_level_idx_0: u5,
    tier: u8,
    bit_depth: u8,
};

/// Parses an AV1CodecConfigurationRecord (`av1C` / Matroska V_AV1 CodecPrivate) per AV1-ISOBMFF §2.3.3.
pub fn parseAv1CodecConfig(av1c: []const u8) ?Av1CodecConfig {
    if (av1c.len < 4) return null;
    // Byte 0: marker (1 bit = 1) | version (7 bits = 1) => 0x81
    if ((av1c[0] & 0x80) == 0 or (av1c[0] & 0x7F) != 1) return null;

    const seq_profile: u3 = @intCast((av1c[1] >> 5) & 0x07);
    const seq_level_idx_0: u5 = @intCast(av1c[1] & 0x1F);
    const tier: u8 = if (((av1c[2] >> 7) & 0x01) != 0) 'H' else 'M';
    const high_bitdepth = ((av1c[2] >> 6) & 0x01) != 0;
    const twelve_bit = ((av1c[2] >> 5) & 0x01) != 0;
    const bit_depth: u8 = if (!high_bitdepth)
        8
    else if (seq_profile == 2 and twelve_bit)
        12
    else
        10;

    return .{
        .seq_profile = seq_profile,
        .seq_level_idx_0 = seq_level_idx_0,
        .tier = tier,
        .bit_depth = bit_depth,
    };
}

/// Extracts the `av1C` payload from a raw ISOBMFF `stsd` box containing an `av01` visual sample entry.
pub fn extractAv1cFromStsd(stsd_raw: []const u8) ?[]const u8 {
    // 16-byte stsd FullBox header + 86-byte VisualSampleEntry header = 102 bytes
    const child_start: usize = 16 + 86;
    if (stsd_raw.len < child_start + 8) return null;

    var pos: usize = child_start;
    while (pos + 8 <= stsd_raw.len) {
        const box_size = std.mem.readInt(u32, stsd_raw[pos..][0..4], .big);
        if (box_size < 8 or pos + box_size > stsd_raw.len) break;
        if (std.mem.eql(u8, stsd_raw[pos + 4 ..][0..4], "av1C")) {
            return stsd_raw[pos + 8 .. pos + box_size];
        }
        pos += box_size;
    }
    return null;
}

fn formatAv1CodecString(allocator: std.mem.Allocator, width: u32, height: u32, av1c: ?[]const u8) !CodecResult {
    if (av1c) |payload| {
        if (parseAv1CodecConfig(payload)) |cfg| {
            const dynamic_str = try std.fmt.allocPrint(
                allocator,
                "video/mp4; codecs=\"av01.{d}.{d:0>2}{c}.{d:0>2}, mp4a.40.2\"",
                .{ cfg.seq_profile, cfg.seq_level_idx_0, cfg.tier, cfg.bit_depth },
            );
            return CodecResult{ .dynamic_str = dynamic_str };
        }
    }

    // Fallback when av1C is unavailable: derive level from luma resolution
    const luma: u64 = @as(u64, width) * @as(u64, height);
    const level: u8 = if (luma > 8_847_360) 16 else if (luma > 2_073_600) 12 else if (luma > 921_600) 8 else 5;
    const dynamic_str = try std.fmt.allocPrint(
        allocator,
        "video/mp4; codecs=\"av01.0.{d:0>2}M.08, mp4a.40.2\"",
        .{level},
    );
    return CodecResult{ .dynamic_str = dynamic_str };
}

fn findChildBoxPayloadInStsd(stsd_raw: []const u8, fourcc: *const [4]u8) ?[]const u8 {
    // VisualSampleEntry inside stsd: 16-byte stsd header + 86-byte visual sample entry header = 102
    if (stsd_raw.len < 110) return null;
    var pos: usize = 102;
    while (pos + 8 <= stsd_raw.len) {
        const bsize: usize = std.mem.readInt(u32, stsd_raw[pos..][0..4], .big);
        if (bsize < 8 or pos + bsize > stsd_raw.len) break;
        if (std.mem.eql(u8, stsd_raw[pos + 4 ..][0..4], fourcc)) {
            return stsd_raw[pos + 8 .. pos + bsize];
        }
        pos += bsize;
    }
    return null;
}

fn formatAvcCodecString(allocator: std.mem.Allocator, avcc: ?[]const u8) !CodecResult {
    if (avcc) |c| {
        // AVCDecoderConfigurationRecord: [0]=version(1), [1]=AVCProfileIndication, [2]=profile_compatibility, [3]=AVCLevelIndication
        if (c.len >= 4 and c[0] == 1) {
            const dynamic_str = try std.fmt.allocPrint(
                allocator,
                "video/mp4; codecs=\"avc1.{x:0>2}{x:0>2}{x:0>2}, mp4a.40.2\"",
                .{ c[1], c[2], c[3] },
            );
            return CodecResult{ .dynamic_str = dynamic_str };
        }
    }
    return CodecResult{ .static_str = "video/mp4; codecs=\"avc1.4d401e, mp4a.40.2\"" };
}

fn formatHevcCodecString(allocator: std.mem.Allocator, fourcc: []const u8, width: u32, height: u32, hvcc: ?[]const u8) !CodecResult {
    if (hvcc) |c| {
        // HEVCDecoderConfigurationRecord: [0]=version(1), [1]=space(2)|tier(1)|profile(5), [12]=general_level_idc
        if (c.len >= 13 and c[0] == 1) {
            const profile_idc: u8 = c[1] & 0x1F;
            const tier_char: u8 = if ((c[1] & 0x20) != 0) 'H' else 'L';
            const level_idc: u8 = c[12];
            if (profile_idc > 0 and level_idc > 0) {
                const dynamic_str = try std.fmt.allocPrint(
                    allocator,
                    "video/mp4; codecs=\"{s}.{d}.4.{c}{d}.B0, mp4a.40.2\"",
                    .{ fourcc, profile_idc, tier_char, level_idc },
                );
                return CodecResult{ .dynamic_str = dynamic_str };
            }
        }
    }
    const luma = width * height;
    const min_level: u32 = if (luma > 8_912_896) 156 else if (luma > 2_228_224) 150 else if (luma > 983_040) 120 else 93;
    const dynamic_str = try std.fmt.allocPrint(allocator, "video/mp4; codecs=\"{s}.2.4.L{d}.B0, mp4a.40.2\"", .{ fourcc, min_level });
    return CodecResult{ .dynamic_str = dynamic_str };
}

/// Computes browser-compatible video MIME codec string based on container CodecID, resolution, and optional CodecPrivate.
pub fn getVideoCodecString(
    allocator: std.mem.Allocator,
    codec_id: []const u8,
    width: u32,
    height: u32,
    codec_private: ?[]const u8,
) !CodecResult {
    if (std.mem.eql(u8, codec_id, "V_MPEG4/ISO/AVC")) {
        return formatAvcCodecString(allocator, codec_private);
    } else if (std.mem.eql(u8, codec_id, "V_MPEGH/ISO/HEVC")) {
        return formatHevcCodecString(allocator, "hev1", width, height, codec_private);
    } else if (std.mem.eql(u8, codec_id, "V_AV1")) {
        return formatAv1CodecString(allocator, width, height, codec_private);
    } else if (std.mem.eql(u8, codec_id, "V_VP9")) {
        return CodecResult{ .static_str = "video/mp4; codecs=\"vp09.00.10.08, mp4a.40.2\"" };
    }
    return CodecResult{};
}

/// Computes browser-compatible video MIME codec string based on ISOBMFF 4-character FourCC, resolution, and optional stsd box.
pub fn getVideoCodecStringFromFourCC(
    allocator: std.mem.Allocator,
    fourcc: [4]u8,
    width: u32,
    height: u32,
    stsd_raw: ?[]const u8,
) !CodecResult {
    if (std.mem.eql(u8, &fourcc, "avc1")) {
        const avcc = if (stsd_raw) |s| findChildBoxPayloadInStsd(s, "avcC") else null;
        return formatAvcCodecString(allocator, avcc);
    } else if (std.mem.eql(u8, &fourcc, "hev1") or std.mem.eql(u8, &fourcc, "hvc1")) {
        const hvcc = if (stsd_raw) |s| findChildBoxPayloadInStsd(s, "hvcC") else null;
        return formatHevcCodecString(allocator, &fourcc, width, height, hvcc);
    } else if (std.mem.eql(u8, &fourcc, "av01")) {
        const av1c = if (stsd_raw) |s| extractAv1cFromStsd(s) else null;
        return formatAv1CodecString(allocator, width, height, av1c);
    } else if (std.mem.eql(u8, &fourcc, "vp09")) {
        return CodecResult{ .static_str = "video/mp4; codecs=\"vp09.00.10.08, mp4a.40.2\"" };
    }
    return CodecResult{ .static_str = "video/mp4; codecs=\"avc1.4d401e, mp4a.40.2\"" };
}

/// Comptime perfect hash map for exact codec ID/FourCC to display name lookups.
const codec_display_map = std.StaticStringMap([]const u8).initComptime(.{
    .{ "A_AC3", "AC-3 (Dolby Digital)" },
    .{ "ac-3", "AC-3 (Dolby Digital)" },
    .{ "sac3", "AC-3 (Dolby Digital)" },
    .{ "A_EAC3", "E-AC-3 (Dolby Digital Plus)" },
    .{ "ec-3", "E-AC-3 (Dolby Digital Plus)" },
    .{ "A_AAC", "AAC-LC" },
    .{ "mp4a", "AAC-LC" },
    .{ ".mp3", "MP3" },
    .{ "mp3", "MP3" },
    .{ "mp3 ", "MP3" },
    .{ "A_MPEG/L3", "MP3" },
    .{ "A_MPEG/L2", "MP2" },
    .{ "A_MPEG/L1", "MP1" },
    .{ "A_DTS", "DTS" },
    .{ "dts ", "DTS" },
    .{ "dtsc", "DTS" },
    .{ "dtsh", "DTS" },
    .{ "dts-hd", "DTS" },
    .{ "A_FLAC", "FLAC" },
    .{ "flac", "FLAC" },
    .{ "A_OPUS", "Opus" },
    .{ "Opus", "Opus" },
    .{ "opus", "Opus" },
    .{ "A_VORBIS", "Vorbis" },
    .{ "vorbis", "Vorbis" },
    .{ "A_TRUEHD", "TrueHD" },
    .{ "mlpa", "TrueHD" },
});

/// Maps container audio codec IDs or sample FourCCs to clean, human-readable display names.
pub fn getAudioCodecDisplayName(codec_id_or_fourcc: []const u8) []const u8 {
    // O(1) exact match via comptime perfect hash
    if (codec_display_map.get(codec_id_or_fourcc)) |name| return name;
    // Prefix fallback for codec families with sub-variants
    if (std.mem.startsWith(u8, codec_id_or_fourcc, "A_DTS")) return "DTS";
    if (std.mem.startsWith(u8, codec_id_or_fourcc, "A_MPEG/L3")) return "MP3";
    if (std.mem.startsWith(u8, codec_id_or_fourcc, "A_MPEG/L2")) return "MP2";
    if (std.mem.startsWith(u8, codec_id_or_fourcc, "A_MPEG/L1")) return "MP1";
    if (std.mem.startsWith(u8, codec_id_or_fourcc, "A_PCM")) return "PCM";
    if (codec_id_or_fourcc.len > 0) return codec_id_or_fourcc;
    return "Unknown";
}
