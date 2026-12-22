const std = @import("std");
const streamer = @import("mkv_streamer.zig");
const cues = @import("../cues.zig");

const streamMkvGeneric = streamer.streamMkvGeneric;
const canStreamMkvNatively = streamer.canStreamMkvNatively;

fn streamAndVerifyFmp4(
    allocator: std.mem.Allocator,
    io: std.Io,
    in_path: [:0]const u8,
    out_path: []const u8,
    start_time_sec: f64,
    audio_stream_index: i32,
    max_fragments: usize,
) !void {
    try std.Io.Dir.cwd().createDirPath(io, "tmp");
    defer std.Io.Dir.cwd().deleteFile(io, out_path) catch {};

    {
        const out_file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
        defer out_file.close(io);

        var out_buf: [65536]u8 = undefined;
        var out_writer = out_file.writer(io, &out_buf);

        var has_error = false;
        try streamMkvGeneric(
            allocator,
            io,
            in_path,
            start_time_sec,
            audio_stream_index,
            &out_writer.interface,
            &has_error,
            max_fragments,
            .native,
        );
        try out_writer.flush();
        try std.testing.expect(!has_error);
    }

    const out_bytes = try std.Io.Dir.cwd().readFileAlloc(io, out_path, allocator, std.Io.Limit.limited(16 * 1024 * 1024));
    defer allocator.free(out_bytes);

    try std.testing.expect(out_bytes.len > 64);
    try std.testing.expect(std.mem.indexOf(u8, out_bytes, "ftyp") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_bytes, "moov") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_bytes, "moof") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_bytes, "mdat") != null);
}

test "generate MKV fMP4 fragments with H.264 and AAC 2.0 passthrough" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/h264_multi_audio.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, 2));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_h264_aac20.mp4", 0.0, 2, 3);
}

test "generate MKV fMP4 fragments with H.264 and AC-3 2.0 transcoding" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/h264_multi_audio.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, 1));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_h264_ac3_20.mp4", 0.0, 1, 3);
}

test "compare seek in synthetic MKV for AAC passthrough vs AC-3 transcoding" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/h264_multi_audio.mkv";

    const seek_pts = try cues.getKeyframePts(io, path, 3.0);
    try std.testing.expect(seek_pts >= 2.0 and seek_pts <= 3.0);

    // Track 2: AAC 2.0 passthrough
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_seek_aac.mp4", 3.0, 2, 2);

    // Track 1: AC-3 2.0 transcode
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_seek_ac3.mp4", 3.0, 1, 2);
}

test "generate MKV fMP4 fragments with 5.1 AAC downmixing" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/surround_audio.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, 1));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_aac_51.mp4", 0.0, 1, 3);
}

test "generate MKV fMP4 fragments with AC-3 5.1 transcoding" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/surround_audio.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, 2));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_ac3_51.mp4", 0.0, 2, 3);
}

test "generate MKV fMP4 fragments with Pure Zig E-AC-3 5.1 transcoding" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/surround_audio.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, 3));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_eac3_51.mp4", 0.0, 3, 2);
}

test "generate MKV fMP4 fragments with DTS 5.1 transcoding" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/surround_audio.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, 4));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_dts_51.mp4", 0.0, 4, 2);
}

test "stream synthetic HEVC MKV at 0.0s and seek at 3.0s" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const path = "tests/fixtures/hevc_aac.mkv";

    try std.testing.expect(canStreamMkvNatively(allocator, io, path, -1));
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_hevc_0s.mp4", 0.0, -1, 3);

    const seek_pts = try cues.getKeyframePts(io, path, 3.0);
    try std.testing.expect(seek_pts >= 2.0 and seek_pts <= 3.0);
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_hevc_3s.mp4", 3.0, -1, 2);
}

test "stream synthetic AV1 10-bit MKV at 0.0s and seek at 3.0s" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const native_metadata = @import("../metadata.zig");
    const path = "tests/fixtures/av1_10bit_aac.mkv";

    // 1. Verify native streamability and dynamic 10-bit av1C MIME codec string
    try std.testing.expect(canStreamMkvNatively(allocator, io, path, -1));

    const minfo = try native_metadata.getMediaInfo(allocator, io, path);
    defer minfo.deinit(allocator);
    try std.testing.expect(std.mem.startsWith(u8, minfo.codec_str, "video/mp4; codecs=\"av01.0."));
    try std.testing.expect(std.mem.indexOf(u8, minfo.codec_str, ".10, mp4a.40.2\"") != null);
    try std.testing.expectEqual(@as(usize, 1), minfo.audio_tracks.len);
    try std.testing.expectEqual(@as(usize, 1), minfo.subtitle_tracks.len);

    // 2. Stream first 3 GOP fragments from 0.0s
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_av1_0s.mp4", 0.0, 1, 3);

    // 3. Seek to 3.0s via Matroska Cues and stream 2 GOP fragments
    const seek_pts = try cues.getKeyframePts(io, path, 3.0);
    try std.testing.expect(seek_pts >= 2.0 and seek_pts <= 3.0);
    try streamAndVerifyFmp4(allocator, io, path, "tmp/test_av1_3s.mp4", 3.0, 1, 2);
}

test "BlockReader: Matroska v1 BlockGroup keyframe detection with and without ReferenceBlock" {
    const block_reader = @import("block_reader.zig");
    const testing = std.testing;

    // Cluster (0x1F43B675) containing:
    //   1. Timestamp = 1000 (0xE7, len 2, 0x03 0xE8)
    //   2. BlockGroup #1: Block (track=1, rel_tc=0, flags=0, 2-byte payload) + BlockDuration (0x9B, len 1, 40) -> KEYFRAME
    //   3. BlockGroup #2: Block (track=1, rel_tc=40, flags=0, 2-byte payload) + ReferenceBlock (0xFB, len 1, -40) -> P-FRAME
    //   4. BlockGroup #3: ReferenceBlock (0xFB, len 1, -40) BEFORE Block (track=1, rel_tc=80, flags=0, 2-byte payload) -> P-FRAME
    const block1 = [_]u8{ 0xA1, 0x86, 0x81, 0x00, 0x00, 0x00, 0xAA, 0xBB }; // 8 bytes
    const dur1 = [_]u8{ 0x9B, 0x81, 0x28 }; // 3 bytes -> bg1 payload = 11 bytes (0x8B)
    const block2 = [_]u8{ 0xA1, 0x86, 0x81, 0x00, 0x28, 0x00, 0xCC, 0xDD }; // 8 bytes
    const ref2 = [_]u8{ 0xFB, 0x81, 0xD8 }; // 3 bytes -> bg2 payload = 11 bytes (0x8B)
    const ref3 = [_]u8{ 0xFB, 0x81, 0xD8 }; // 3 bytes
    const block3 = [_]u8{ 0xA1, 0x86, 0x81, 0x00, 0x50, 0x00, 0xEE, 0xFF }; // 8 bytes -> bg3 payload = 11 bytes (0x8B)

    const ts_elem = [_]u8{ 0xE7, 0x82, 0x03, 0xE8 }; // 4 bytes
    const bg1_hdr = [_]u8{ 0xA0, 0x8B }; // 2 bytes (+ 11 = 13)
    const bg2_hdr = [_]u8{ 0xA0, 0x8B }; // 2 bytes (+ 11 = 13)
    const bg3_hdr = [_]u8{ 0xA0, 0x8B }; // 2 bytes (+ 11 = 13)
    // Cluster payload = 4 + 13 + 13 + 13 = 43 bytes (0x80 | 43 = 0xAB)
    const cluster_hdr = [_]u8{ 0x1F, 0x43, 0xB6, 0x75, 0xAB }; // 5 bytes

    const stream_bytes = cluster_hdr ++ ts_elem ++ bg1_hdr ++ block1 ++ dur1 ++ bg2_hdr ++ block2 ++ ref2 ++ bg3_hdr ++ ref3 ++ block3;

    var reader = std.Io.Reader.fixed(&stream_bytes);
    var br = block_reader.BlockReader.init(&reader, 1_000_000);
    var pos: u64 = 0;

    // 1. BlockGroup #1: no ReferenceBlock, trailing BlockDuration -> keyframe
    const b1 = (try br.readNextBlock(&pos)).?;
    try testing.expectEqual(@as(u64, 1), b1.track_num);
    try testing.expectEqual(@as(u64, 1000), b1.pts_ms);
    try testing.expect(b1.is_keyframe);
    try testing.expectEqual(@as(u32, 2), b1.payload_size);
    // Exact end of BG #1 = 5 (cluster_hdr) + 4 (ts) + 13 (bg1) = 22
    try testing.expectEqual(@as(u64, 22), pos);

    // 2. BlockGroup #2: ReferenceBlock after Block -> non-keyframe
    const b2 = (try br.readNextBlock(&pos)).?;
    try testing.expectEqual(@as(u64, 1040), b2.pts_ms);
    try testing.expect(!b2.is_keyframe);
    try testing.expectEqual(@as(u64, 35), pos);

    // 3. BlockGroup #3: ReferenceBlock before Block -> non-keyframe
    const b3 = (try br.readNextBlock(&pos)).?;
    try testing.expectEqual(@as(u64, 1080), b3.pts_ms);
    try testing.expect(!b3.is_keyframe);
    try testing.expectEqual(@as(u64, 48), pos);

    // 4. EOF
    try testing.expect((try br.readNextBlock(&pos)) == null);
}

test "streamMkvGeneric on synthetic Matroska v1 BlockGroup-only MKV emits Fragment 1" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const testing = std.testing;

    std.Io.Dir.cwd().createDirPath(io, "tmp") catch {};
    const in_path = "tmp/test_mkv_v1_blockgroup.mkv";
    const out_path = "tmp/test_mkv_v1_blockgroup.mp4";
    defer std.Io.Dir.cwd().deleteFile(io, in_path) catch {};

    // Build minimal valid Matroska v1 file with Tracks (V_MPEG4/ISO/AVC + minimal avcC) and 1 Cluster of BlockGroups
    const ebml_header = [_]u8{ 0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01 };
    const track_num = [_]u8{ 0xD7, 0x81, 0x01 };
    const track_type = [_]u8{ 0x83, 0x81, 0x01 }; // Video
    const codec_id = [_]u8{ 0x86, 0x8F } ++ "V_MPEG4/ISO/AVC".*;
    // Minimal 7-byte avcC record
    const codec_private = [_]u8{ 0x63, 0xA2, 0x87, 0x01, 0x64, 0x00, 0x1F, 0xFF, 0xE0, 0x00 };
    const video_elem = [_]u8{ 0xE0, 0x88, 0xB0, 0x82, 0x02, 0x80, 0xBA, 0x82, 0x01, 0xE0 }; // 640x480
    const trk_body = track_num ++ track_type ++ codec_id ++ codec_private ++ video_elem;
    const trk_entry = [_]u8{ 0xAE, @as(u8, 0x80) | @as(u8, @intCast(trk_body.len)) } ++ trk_body;
    const tracks_elem = [_]u8{ 0x16, 0x54, 0xAE, 0x6B, @as(u8, 0x80) | @as(u8, @intCast(trk_entry.len)) } ++ trk_entry;

    // Cluster with 1 keyframe BlockGroup (no ReferenceBlock) and 1 P-frame BlockGroup (with ReferenceBlock)
    const ts_elem = [_]u8{ 0xE7, 0x81, 0x00 };
    const bg_kf = [_]u8{ 0xA0, 0x88, 0xA1, 0x86, 0x81, 0x00, 0x00, 0x00, 0x00, 0x01 };
    const bg_pf = [_]u8{ 0xA0, 0x8B, 0xA1, 0x86, 0x81, 0x00, 0x28, 0x00, 0x00, 0x02, 0xFB, 0x81, 0xD8 };
    const cluster_body = ts_elem ++ bg_kf ++ bg_pf;
    const cluster_elem = [_]u8{ 0x1F, 0x43, 0xB6, 0x75, @as(u8, 0x80) | @as(u8, @intCast(cluster_body.len)) } ++ cluster_body;

    const seg_body = tracks_elem ++ cluster_elem;
    const seg_hdr = [_]u8{ 0x18, 0x53, 0x80, 0x67, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, @intCast(seg_body.len) };
    const mkv_bytes = ebml_header ++ seg_hdr ++ seg_body;

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = in_path, .data = &mkv_bytes });

    try testing.expect(canStreamMkvNatively(allocator, io, in_path, -1));
    try streamAndVerifyFmp4(allocator, io, in_path, out_path, 0.0, -1, 2);
}
