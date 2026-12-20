const std = @import("std");
const streamer = @import("mkv_streamer.zig");
const cues = @import("../cues.zig");

const streamMkvGeneric = streamer.streamMkvGeneric;
const canStreamMkvNatively = streamer.canStreamMkvNatively;

test "generate MKV fMP4 fragments for Sof Ha Olam Smola" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    var has_error = false;
    try streamMkvGeneric(
        allocator,
        io,
        "/Users/borisk/Movies/Sratim/Movies/Sof Ha Olam Smola (2004).mkv",
        0.0,
        2, // Hebrew AAC track
        &out_writer.interface,
        &has_error,
        3, // 3 fragments
        .native,
    );
    try out_writer.flush();
}

test "generate MKV fMP4 fragments with AC3 audio transcoding" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_ac3_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    var has_error = false;
    // Track 1 of Sof Ha Olam Smola is AC3 (Russian)
    try streamMkvGeneric(
        allocator,
        io,
        "/Users/borisk/Movies/Sratim/Movies/Sof Ha Olam Smola (2004).mkv",
        0.0,
        1, // Russian AC3 track
        &out_writer.interface,
        &has_error,
        3, // 3 fragments
        .native,
    );
    try out_writer.flush();
}

test "generate MKV fMP4 fragments for Pressure (2026).mkv AC3" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/pressure_streamed.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    var has_error = false;
    _ = streamMkvGeneric(
        allocator,
        io,
        "testvideo/Pressure (2026).mkv",
        0.0,
        2, // AC3 5.1 track
        &out_writer.interface,
        &has_error,
        20, // 20 fragments
        .native,
    ) catch return;
    try out_writer.flush();
}

test "generate MKV fMP4 fragments for Tuner.mkv with 5.1 AAC downmixing" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_tuner_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    var has_error = false;
    try streamMkvGeneric(
        allocator,
        io,
        "/Users/borisk/Movies/Sratim/Movies/Tuner.mkv",
        0.0,
        1, // 5.1 AAC track
        &out_writer.interface,
        &has_error,
        50, // 50 fragments
        .native,
    );
    try out_writer.flush();
    try std.testing.expect(!has_error);
}

test "generate MKV fMP4 fragments for Along Came Polly with AC3 5.1" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_polly_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    var has_error = false;
    try streamMkvGeneric(
        allocator,
        io,
        "/Users/borisk/Movies/Sratim/Movies/Along Came Polly (2004).mkv",
        0.0,
        1, // AC3 5.1 track
        &out_writer.interface,
        &has_error,
        3, // 3 fragments
        .native,
    );
    try out_writer.flush();
}

test "generate MKV fMP4 fragments for Night at the Museum with DTS 5.1" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const museum_path = "/Users/borisk/Movies/Sratim/Movies/Ночь в музее_Секрет гробницы.1080p. Ton.mkv";
    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_dts_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    try std.testing.expect(canStreamMkvNatively(allocator, io, museum_path, 1));

    var has_error = false;
    try streamMkvGeneric(
        allocator,
        io,
        museum_path,
        0.0,
        1, // DTS 5.1 track
        &out_writer.interface,
        &has_error,
        3, // 3 fragments
        .native,
    );
    try out_writer.flush();
}

test "generate MKV fMP4 fragments for Fiddler on the Roof with AC3 2.0" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_fiddler_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    var has_error = false;
    try streamMkvGeneric(
        allocator,
        io,
        "/Users/borisk/Movies/Sratim/Movies/Fiddler.on.the.Roof.1971.1080p.BluRay.x264-DiVULGED.mkv",
        0.0,
        2, // AC3 2.0 commentary track
        &out_writer.interface,
        &has_error,
        3, // 3 fragments
        .native,
    );
    try out_writer.flush();
}

test "generate MKV fMP4 fragments for Fiddler on the Roof with DTS 5.1" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const fiddler_path = "/Users/borisk/Movies/Sratim/Movies/Fiddler.on.the.Roof.1971.1080p.BluRay.x264-DiVULGED.mkv";
    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/mkv_test_fiddler_dts_out.mp4", .{}) catch return;
    defer out_file.close(io);

    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);

    try std.testing.expect(canStreamMkvNatively(allocator, io, fiddler_path, 1));

    var has_error = false;
    try streamMkvGeneric(
        allocator,
        io,
        fiddler_path,
        0.0,
        1, // DTS 5.1 track
        &out_writer.interface,
        &has_error,
        3, // 3 fragments
        .native,
    );
    try out_writer.flush();
}

test "compare seek in Sof Ha Olam Smola AAC vs AC3" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const file_path = "/Users/borisk/Movies/Sratim/Movies/Sof Ha Olam Smola (2004).mkv";

    const seek_res = cues.findCueSeekPosition(io, file_path, 60.0) catch return;
    _ = seek_res;

    // Track 2: AAC (passthrough)
    {
        const out_file = std.Io.Dir.cwd().createFile(io, "tmp/seek_sof_aac.mp4", .{}) catch return;
        defer out_file.close(io);
        var out_buf: [65536]u8 = undefined;
        var out_writer = out_file.writer(io, &out_buf);
        var has_error = false;
        try streamMkvGeneric(allocator, io, file_path, 60.0, 2, &out_writer.interface, &has_error, 2, .native);
        try out_writer.flush();
    }

    // Track 1: AC3 (transcode)
    {
        const out_file = std.Io.Dir.cwd().createFile(io, "tmp/seek_sof_ac3.mp4", .{}) catch return;
        defer out_file.close(io);
        var out_buf: [65536]u8 = undefined;
        var out_writer = out_file.writer(io, &out_buf);
        var has_error = false;
        try streamMkvGeneric(allocator, io, file_path, 60.0, 1, &out_writer.interface, &has_error, 2, .native);
        try out_writer.flush();
    }
}

test "streamMkvGeneric on tests/Reacher.mkv with Pure Zig E-AC-3 transcode" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const file_path = "tests/Reacher.mkv";

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/reacher_native_eac3.mp4", .{}) catch return;
    defer out_file.close(io);
    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);
    var has_error = false;

    try streamMkvGeneric(
        allocator,
        io,
        file_path,
        0.0,
        1,
        &out_writer.interface,
        &has_error,
        2,
        .native,
    );
    try out_writer.flush();
    try std.testing.expect(!has_error);
}

test "streamMkvGeneric on AV1 video track" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const file_path = "tmp/test_video_av1.mkv";

    const in_file = std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only }) catch return;
    in_file.close(io);

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/av1_streamed.mp4", .{}) catch return;
    defer out_file.close(io);
    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);
    var has_error = false;

    try streamMkvGeneric(
        allocator,
        io,
        file_path,
        0.0,
        1,
        &out_writer.interface,
        &has_error,
        2,
        .native,
    );
    try out_writer.flush();
    try std.testing.expect(!has_error);
}

test "stream The Gentlemen at 0.0s" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const file_path = "testvideo/The.Gentlemen.S01E01.Refined.Aggression.1080p.NF.WEB-DL.H.265-EniaHD.mkv";

    const in_file = std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only }) catch return;
    in_file.close(io);

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/gentlemen_test_0s.mp4", .{}) catch return;
    defer out_file.close(io);
    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);
    var has_error = false;

    try streamMkvGeneric(
        allocator,
        io,
        file_path,
        0.0,
        -1,
        &out_writer.interface,
        &has_error,
        3,
        .native,
    );
    try out_writer.flush();
    try std.testing.expect(!has_error);
}

test "stream The Gentlemen at 60.0s" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const file_path = "testvideo/The.Gentlemen.S01E01.Refined.Aggression.1080p.NF.WEB-DL.H.265-EniaHD.mkv";

    const in_file = std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only }) catch return;
    in_file.close(io);

    const seek_pts = try cues.getKeyframePts(io, file_path, 60.0);
    try std.testing.expect(seek_pts >= 50.0 and seek_pts <= 60.0);
    try std.testing.expectApproxEqAbs(@as(f64, 55.253), seek_pts, 0.01);

    const out_file = std.Io.Dir.cwd().createFile(io, "tmp/gentlemen_test_60s.mp4", .{}) catch return;
    defer out_file.close(io);
    var out_buf: [65536]u8 = undefined;
    var out_writer = out_file.writer(io, &out_buf);
    var has_error = false;

    try streamMkvGeneric(
        allocator,
        io,
        file_path,
        60.0,
        -1,
        &out_writer.interface,
        &has_error,
        3,
        .native,
    );
    try out_writer.flush();
    try std.testing.expect(!has_error);
}

test "stream Pride and Prejudice AV1 10-bit MKV at 0.0s and 60.0s" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const native_metadata = @import("../metadata.zig");
    const file_path = "tests/Pride.and.Prejudice.2026.S01E01.1080p.AV1.10bit-MeGusta.mkv";

    const in_file = std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only }) catch return;
    in_file.close(io);

    // 1. Verify native streamability and dynamic 10-bit av1C MIME codec string
    try std.testing.expect(canStreamMkvNatively(allocator, io, file_path, -1));

    const minfo = try native_metadata.getMediaInfo(allocator, io, file_path);
    defer minfo.deinit(allocator);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"av01.0.08M.10, mp4a.40.2\"", minfo.codec_str);
    try std.testing.expectEqual(@as(usize, 1), minfo.audio_tracks.len);
    try std.testing.expectEqual(@as(usize, 1), minfo.subtitle_tracks.len);

    // 2. Stream first 3 GOP fragments from 0.0s
    {
        const out_file = try std.Io.Dir.cwd().createFile(io, "tmp/pride_av1_0s.mp4", .{});
        defer out_file.close(io);
        var out_buf: [65536]u8 = undefined;
        var out_writer = out_file.writer(io, &out_buf);
        var has_error = false;
        try streamMkvGeneric(allocator, io, file_path, 0.0, 1, &out_writer.interface, &has_error, 3, .native);
        try out_writer.flush();
        try std.testing.expect(!has_error);
    }

    // 3. Seek to 60.0s via Matroska Cues and stream 2 GOP fragments
    {
        const seek_pts = try cues.getKeyframePts(io, file_path, 60.0);
        try std.testing.expect(seek_pts > 0.0 and seek_pts <= 60.0);

        const out_file = try std.Io.Dir.cwd().createFile(io, "tmp/pride_av1_60s.mp4", .{});
        defer out_file.close(io);
        var out_buf: [65536]u8 = undefined;
        var out_writer = out_file.writer(io, &out_buf);
        var has_error = false;
        try streamMkvGeneric(allocator, io, file_path, 60.0, 1, &out_writer.interface, &has_error, 2, .native);
        try out_writer.flush();
        try std.testing.expect(!has_error);
    }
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
    defer std.Io.Dir.cwd().deleteFile(io, out_path) catch {};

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

    {
        const out_file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
        defer out_file.close(io);
        var out_buf: [65536]u8 = undefined;
        var out_writer = out_file.writer(io, &out_buf);
        var has_error = false;
        try streamMkvGeneric(allocator, io, in_path, 0.0, -1, &out_writer.interface, &has_error, 2, .native);
        try out_writer.flush();
        try testing.expect(!has_error);
    }

    const out_bytes = try std.Io.Dir.cwd().readFileAlloc(io, out_path, allocator, std.Io.Limit.limited(1024 * 1024));
    defer allocator.free(out_bytes);
    try testing.expect(std.mem.indexOf(u8, out_bytes, "ftyp") != null);
    try testing.expect(std.mem.indexOf(u8, out_bytes, "moov") != null);
    try testing.expect(std.mem.indexOf(u8, out_bytes, "moof") != null);
    try testing.expect(std.mem.indexOf(u8, out_bytes, "mdat") != null);
}
