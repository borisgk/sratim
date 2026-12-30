const std = @import("std");
const ebml = @import("ebml.zig");
const native_subtitles = @import("subtitles.zig");

fn appendEbmlId(out: *std.ArrayList(u8), allocator: std.mem.Allocator, id: u32) !void {
    if (id <= 0xFF) {
        try out.append(allocator, @intCast(id));
    } else if (id <= 0xFFFF) {
        try out.append(allocator, @intCast((id >> 8) & 0xFF));
        try out.append(allocator, @intCast(id & 0xFF));
    } else if (id <= 0xFFFFFF) {
        try out.append(allocator, @intCast((id >> 16) & 0xFF));
        try out.append(allocator, @intCast((id >> 8) & 0xFF));
        try out.append(allocator, @intCast(id & 0xFF));
    } else {
        try out.append(allocator, @intCast((id >> 24) & 0xFF));
        try out.append(allocator, @intCast((id >> 16) & 0xFF));
        try out.append(allocator, @intCast((id >> 8) & 0xFF));
        try out.append(allocator, @intCast(id & 0xFF));
    }
}

fn appendEbmlSize(out: *std.ArrayList(u8), allocator: std.mem.Allocator, size: usize) !void {
    if (size < 0x7F) {
        try out.append(allocator, @intCast(0x80 | size));
    } else if (size < 0x3FFF) {
        try out.append(allocator, @intCast(0x40 | ((size >> 8) & 0x3F)));
        try out.append(allocator, @intCast(size & 0xFF));
    } else if (size < 0x1FFFFF) {
        try out.append(allocator, @intCast(0x20 | ((size >> 16) & 0x1F)));
        try out.append(allocator, @intCast((size >> 8) & 0xFF));
        try out.append(allocator, @intCast(size & 0xFF));
    } else {
        try out.append(allocator, @intCast(0x10 | ((size >> 24) & 0x0F)));
        try out.append(allocator, @intCast((size >> 16) & 0xFF));
        try out.append(allocator, @intCast((size >> 8) & 0xFF));
        try out.append(allocator, @intCast(size & 0xFF));
    }
}

fn appendEbmlElem(out: *std.ArrayList(u8), allocator: std.mem.Allocator, id: u32, payload: []const u8) !void {
    try appendEbmlId(out, allocator, id);
    try appendEbmlSize(out, allocator, payload.len);
    try out.appendSlice(allocator, payload);
}

fn appendEbmlUint(out: *std.ArrayList(u8), allocator: std.mem.Allocator, id: u32, val: u64) !void {
    var buf: [8]u8 = undefined;
    var len: usize = 1;
    var tmp = val;
    while (tmp > 0xFF) {
        tmp >>= 8;
        len += 1;
    }
    var i: usize = 0;
    while (i < len) : (i += 1) {
        const shift: u6 = @intCast((len - 1 - i) * 8);
        buf[i] = @intCast((val >> shift) & 0xFF);
    }
    try appendEbmlElem(out, allocator, id, buf[0..len]);
}

fn appendBlock(out: *std.ArrayList(u8), allocator: std.mem.Allocator, id: u32, track_num: u8, rel_time_ms: i16, payload: []const u8) !void {
    var block: std.ArrayList(u8) = .empty;
    defer block.deinit(allocator);
    try block.append(allocator, 0x80 | track_num);
    var tc: [2]u8 = undefined;
    std.mem.writeInt(i16, &tc, rel_time_ms, .big);
    try block.appendSlice(allocator, &tc);
    try block.append(allocator, 0x80); // flags (keyframe)
    try block.appendSlice(allocator, payload);
    try appendEbmlElem(out, allocator, id, block.items);
}

fn appendBlockGroup(out: *std.ArrayList(u8), allocator: std.mem.Allocator, track_num: u8, rel_time_ms: i16, duration_ms: u64, payload: []const u8) !void {
    var bg: std.ArrayList(u8) = .empty;
    defer bg.deinit(allocator);
    try appendBlock(&bg, allocator, ebml.ID_BLOCK, track_num, rel_time_ms, payload);
    try appendEbmlUint(&bg, allocator, ebml.ID_BLOCK_DURATION, duration_ms);
    try appendEbmlElem(out, allocator, ebml.ID_BLOCK_GROUP, bg.items);
}

fn zlibCompressAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const comp = try allocator.create(std.compress.flate.Compress);
    defer allocator.destroy(comp);
    const win = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(win);

    var aw = try std.Io.Writer.Allocating.initCapacity(allocator, 64);
    errdefer aw.deinit();

    comp.* = try std.compress.flate.Compress.init(&aw.writer, win, .zlib, .default);
    try comp.writer.writeAll(input);
    try comp.finish();

    return try aw.toOwnedSlice();
}

fn buildSyntheticMkv(
    allocator: std.mem.Allocator,
    content_encodings: ?[]const u8,
    cluster_body: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    // EBML Header (empty payload is sufficient for our parser)
    try appendEbmlElem(&out, allocator, ebml.ID_EBML, &[_]u8{});

    // Segment contents
    var seg: std.ArrayList(u8) = .empty;
    defer seg.deinit(allocator);

    // Info: TimestampScale = 1,000,000 ns (1 ms)
    var info: std.ArrayList(u8) = .empty;
    defer info.deinit(allocator);
    try appendEbmlUint(&info, allocator, ebml.ID_TIMESTAMP_SCALE, 1_000_000);
    try appendEbmlElem(&seg, allocator, ebml.ID_INFO, info.items);

    // Tracks: single subtitle track (stream index 0, track number 1, track type 17)
    var track_entry: std.ArrayList(u8) = .empty;
    defer track_entry.deinit(allocator);
    try appendEbmlUint(&track_entry, allocator, ebml.ID_TRACK_NUMBER, 1);
    try appendEbmlUint(&track_entry, allocator, ebml.ID_TRACK_TYPE, 17);
    if (content_encodings) |ce| {
        try appendEbmlElem(&track_entry, allocator, ebml.ID_CONTENT_ENCODINGS, ce);
    }

    var tracks: std.ArrayList(u8) = .empty;
    defer tracks.deinit(allocator);
    try appendEbmlElem(&tracks, allocator, ebml.ID_TRACK_ENTRY, track_entry.items);
    try appendEbmlElem(&seg, allocator, ebml.ID_TRACKS, tracks.items);

    // Cluster
    var cluster: std.ArrayList(u8) = .empty;
    defer cluster.deinit(allocator);
    try appendEbmlUint(&cluster, allocator, ebml.ID_CLUSTER_TIMESTAMP, 0);
    try cluster.appendSlice(allocator, cluster_body);
    try appendEbmlElem(&seg, allocator, ebml.ID_CLUSTER, cluster.items);

    try appendEbmlElem(&out, allocator, ebml.ID_SEGMENT, seg.items);
    return try out.toOwnedSlice(allocator);
}

fn writeTempMkv(io: std.Io, path: [:0]const u8, data: []const u8) !void {
    std.Io.Dir.cwd().createDirPath(io, "tmp") catch {};
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

test "extractMkvSubtitlesVtt from synthetic subs_multi.mkv" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, "tests/fixtures/subs_multi.mkv", 2, 0.0);
    const text = aw.written();
    try std.testing.expect(std.mem.startsWith(u8, text, "WEBVTT\n\n"));
    try std.testing.expect(std.mem.indexOf(u8, text, "-->") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Hello Synthetic Subtitles!") != null);
}

test "extractNativeSubtitlesVtt from synthetic subs_movtext.mp4" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try native_subtitles.extractNativeSubtitlesVtt(allocator, io, &aw.writer, "tests/fixtures/subs_movtext.mp4", 2, 0.0);
    const text = aw.written();
    try std.testing.expect(std.mem.startsWith(u8, text, "WEBVTT\n\n"));
    try std.testing.expect(std.mem.indexOf(u8, text, "00:00:01.000 --> 00:00:03.000") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Hello Synthetic Subtitles!") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "00:00:04.000 --> 00:00:05.500") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Second Synthetic Cue") != null);
}

test "peekSubtitleSample from synthetic subs_movtext.mp4" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const peek_text = (try native_subtitles.peekSubtitleSample(allocator, io, "tests/fixtures/subs_movtext.mp4", 2)) orelse return error.TestFailed;
    defer allocator.free(peek_text);

    try std.testing.expect(std.mem.indexOf(u8, peek_text, "Hello Synthetic Subtitles!") != null);
}

test "extractNativeSubtitlesVtt multi-track MKV (SRT and SDH SRT)" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const path = "tests/fixtures/subs_multi.mkv";

    // Stream 2 (English SRT)
    {
        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try native_subtitles.extractNativeSubtitlesVtt(allocator, io, &aw.writer, path, 2, 0.0);
        const text = aw.written();
        try std.testing.expect(std.mem.startsWith(u8, text, "WEBVTT\n\n"));
        try std.testing.expect(std.mem.indexOf(u8, text, "Hello Synthetic Subtitles!") != null);
    }

    // Stream 3 (English SDH SRT)
    {
        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try native_subtitles.extractNativeSubtitlesVtt(allocator, io, &aw.writer, path, 3, 0.0);
        const text = aw.written();
        try std.testing.expect(std.mem.startsWith(u8, text, "WEBVTT\n\n"));
        try std.testing.expect(std.mem.indexOf(u8, text, "[MUSIC PLAYING] Hello SDH Subtitles!") != null);
    }
}

test "peekSubtitleSample from synthetic subs_multi.mkv" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const path = "tests/fixtures/subs_multi.mkv";
    const peek_text = (try native_subtitles.peekSubtitleSample(allocator, io, path, 2)) orelse return error.TestFailed;
    defer allocator.free(peek_text);

    try std.testing.expect(std.mem.indexOf(u8, peek_text, "Hello Synthetic Subtitles!") != null);
}

test "MKV ContentEncodings: header stripping (algo 3) in BlockGroup and SimpleBlock" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const tmp_path = "tmp/test_mkv_subs_header_strip.mkv";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    var comp: std.ArrayList(u8) = .empty;
    defer comp.deinit(allocator);
    try appendEbmlUint(&comp, allocator, ebml.ID_CONTENT_COMP_ALGO, 3);
    try appendEbmlElem(&comp, allocator, ebml.ID_CONTENT_COMP_SETTINGS, "Prefix: ");

    var enc: std.ArrayList(u8) = .empty;
    defer enc.deinit(allocator);
    try appendEbmlElem(&enc, allocator, ebml.ID_CONTENT_COMPRESSION, comp.items);

    var ces: std.ArrayList(u8) = .empty;
    defer ces.deinit(allocator);
    try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc.items);

    var cluster: std.ArrayList(u8) = .empty;
    defer cluster.deinit(allocator);
    try appendBlockGroup(&cluster, allocator, 1, 1000, 2000, "BlockGroup Line");
    try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 4000, "SimpleBlock Line");

    const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
    defer allocator.free(mkv_bytes);
    try writeTempMkv(io, tmp_path, mkv_bytes);

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0);
    const text = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, text, "00:00:01.000 --> 00:00:03.000\nPrefix: BlockGroup Line\n\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "00:00:04.000 --> 00:00:07.000\nPrefix: SimpleBlock Line\n\n") != null);

    const peek = (try native_subtitles.peekSubtitleSample(allocator, io, tmp_path, 0)) orelse return error.TestFailed;
    defer allocator.free(peek);
    try std.testing.expect(std.mem.indexOf(u8, peek, "Prefix: BlockGroup Line") != null);
    try std.testing.expect(std.mem.indexOf(u8, peek, "Prefix: SimpleBlock Line") != null);
}

test "MKV ContentEncodings: zlib (explicit algo 0 and default omitted algo)" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const z1 = try zlibCompressAlloc(allocator, "Zlib BlockGroup Cue");
    defer allocator.free(z1);
    const z2 = try zlibCompressAlloc(allocator, "Zlib SimpleBlock Cue");
    defer allocator.free(z2);

    var cluster: std.ArrayList(u8) = .empty;
    defer cluster.deinit(allocator);
    try appendBlockGroup(&cluster, allocator, 1, 500, 1500, z1);
    try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 3000, z2);

    for ([_]bool{ true, false }) |explicit_algo| {
        const tmp_path: [:0]const u8 = if (explicit_algo) "tmp/test_mkv_subs_zlib_explicit.mkv" else "tmp/test_mkv_subs_zlib_default.mkv";
        defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

        var enc: std.ArrayList(u8) = .empty;
        defer enc.deinit(allocator);
        if (explicit_algo) {
            var comp: std.ArrayList(u8) = .empty;
            defer comp.deinit(allocator);
            try appendEbmlUint(&comp, allocator, ebml.ID_CONTENT_COMP_ALGO, 0);
            try appendEbmlElem(&enc, allocator, ebml.ID_CONTENT_COMPRESSION, comp.items);
        }

        var ces: std.ArrayList(u8) = .empty;
        defer ces.deinit(allocator);
        try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc.items);

        const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
        defer allocator.free(mkv_bytes);
        try writeTempMkv(io, tmp_path, mkv_bytes);

        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0);
        const text = aw.written();
        try std.testing.expect(std.mem.indexOf(u8, text, "00:00:00.500 --> 00:00:02.000\nZlib BlockGroup Cue\n\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, text, "00:00:03.000 --> 00:00:06.000\nZlib SimpleBlock Cue\n\n") != null);

        const peek = (try native_subtitles.peekSubtitleSample(allocator, io, tmp_path, 0)) orelse return error.TestFailed;
        defer allocator.free(peek);
        try std.testing.expect(std.mem.indexOf(u8, peek, "Zlib BlockGroup Cue") != null);
        try std.testing.expect(std.mem.indexOf(u8, peek, "Zlib SimpleBlock Cue") != null);
    }
}

test "MKV ContentEncodings: chained order (header strip order 0 + zlib order 1)" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const tmp_path = "tmp/test_mkv_subs_chained.mkv";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    // Encoding 0: header stripping (order 0)
    var comp0: std.ArrayList(u8) = .empty;
    defer comp0.deinit(allocator);
    try appendEbmlUint(&comp0, allocator, ebml.ID_CONTENT_COMP_ALGO, 3);
    try appendEbmlElem(&comp0, allocator, ebml.ID_CONTENT_COMP_SETTINGS, "Chained: ");

    var enc0: std.ArrayList(u8) = .empty;
    defer enc0.deinit(allocator);
    try appendEbmlUint(&enc0, allocator, ebml.ID_CONTENT_ENCODING_ORDER, 0);
    try appendEbmlElem(&enc0, allocator, ebml.ID_CONTENT_COMPRESSION, comp0.items);

    // Encoding 1: zlib (order 1)
    var comp1: std.ArrayList(u8) = .empty;
    defer comp1.deinit(allocator);
    try appendEbmlUint(&comp1, allocator, ebml.ID_CONTENT_COMP_ALGO, 0);

    var enc1: std.ArrayList(u8) = .empty;
    defer enc1.deinit(allocator);
    try appendEbmlUint(&enc1, allocator, ebml.ID_CONTENT_ENCODING_ORDER, 1);
    try appendEbmlElem(&enc1, allocator, ebml.ID_CONTENT_COMPRESSION, comp1.items);

    var ces: std.ArrayList(u8) = .empty;
    defer ces.deinit(allocator);
    try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc0.items);
    try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc1.items);

    const compressed = try zlibCompressAlloc(allocator, "Hello World!");
    defer allocator.free(compressed);

    var cluster: std.ArrayList(u8) = .empty;
    defer cluster.deinit(allocator);
    try appendBlockGroup(&cluster, allocator, 1, 2000, 1000, compressed);

    const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
    defer allocator.free(mkv_bytes);
    try writeTempMkv(io, tmp_path, mkv_bytes);

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0);
    try std.testing.expect(std.mem.indexOf(u8, aw.written(), "00:00:02.000 --> 00:00:03.000\nChained: Hello World!\n\n") != null);

    const peek = (try native_subtitles.peekSubtitleSample(allocator, io, tmp_path, 0)) orelse return error.TestFailed;
    defer allocator.free(peek);
    try std.testing.expect(std.mem.indexOf(u8, peek, "Chained: Hello World!") != null);
}

test "MKV ContentEncodings: scope 2 (CodecPrivate-only) leaves blocks untouched" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const tmp_path = "tmp/test_mkv_subs_scope_codecprivate.mkv";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    var comp: std.ArrayList(u8) = .empty;
    defer comp.deinit(allocator);
    try appendEbmlUint(&comp, allocator, ebml.ID_CONTENT_COMP_ALGO, 0);

    var enc: std.ArrayList(u8) = .empty;
    defer enc.deinit(allocator);
    try appendEbmlUint(&enc, allocator, ebml.ID_CONTENT_ENCODING_SCOPE, 2);
    try appendEbmlElem(&enc, allocator, ebml.ID_CONTENT_COMPRESSION, comp.items);

    var ces: std.ArrayList(u8) = .empty;
    defer ces.deinit(allocator);
    try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc.items);

    var cluster: std.ArrayList(u8) = .empty;
    defer cluster.deinit(allocator);
    try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 1000, "Plaintext Subtitle");

    const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
    defer allocator.free(mkv_bytes);
    try writeTempMkv(io, tmp_path, mkv_bytes);

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0);
    try std.testing.expect(std.mem.indexOf(u8, aw.written(), "Plaintext Subtitle") != null);
}

test "MKV ContentEncodings: rejects encryption (type 1) and bzlib (algo 1)" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var cluster: std.ArrayList(u8) = .empty;
    defer cluster.deinit(allocator);
    try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 1000, "data");

    // Encryption (ContentEncodingType = 1)
    {
        const tmp_path = "tmp/test_mkv_subs_encrypted.mkv";
        defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

        var enc: std.ArrayList(u8) = .empty;
        defer enc.deinit(allocator);
        try appendEbmlUint(&enc, allocator, ebml.ID_CONTENT_ENCODING_TYPE, 1);

        var ces: std.ArrayList(u8) = .empty;
        defer ces.deinit(allocator);
        try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc.items);

        const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
        defer allocator.free(mkv_bytes);
        try writeTempMkv(io, tmp_path, mkv_bytes);

        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try std.testing.expectError(
            error.UnsupportedContentEncoding,
            native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0),
        );
        try std.testing.expect((try native_subtitles.peekSubtitleSample(allocator, io, tmp_path, 0)) == null);
    }

    // bzlib (ContentCompAlgo = 1)
    {
        const tmp_path = "tmp/test_mkv_subs_bzlib.mkv";
        defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

        var comp: std.ArrayList(u8) = .empty;
        defer comp.deinit(allocator);
        try appendEbmlUint(&comp, allocator, ebml.ID_CONTENT_COMP_ALGO, 1);

        var enc: std.ArrayList(u8) = .empty;
        defer enc.deinit(allocator);
        try appendEbmlElem(&enc, allocator, ebml.ID_CONTENT_COMPRESSION, comp.items);

        var ces: std.ArrayList(u8) = .empty;
        defer ces.deinit(allocator);
        try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc.items);

        const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
        defer allocator.free(mkv_bytes);
        try writeTempMkv(io, tmp_path, mkv_bytes);

        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try std.testing.expectError(
            error.UnsupportedContentEncoding,
            native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0),
        );
        try std.testing.expect((try native_subtitles.peekSubtitleSample(allocator, io, tmp_path, 0)) == null);
    }
}

test "MKV ContentEncodings: zip-bomb cap and corrupt zlib block resilience" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var comp: std.ArrayList(u8) = .empty;
    defer comp.deinit(allocator);
    try appendEbmlUint(&comp, allocator, ebml.ID_CONTENT_COMP_ALGO, 0);

    var enc: std.ArrayList(u8) = .empty;
    defer enc.deinit(allocator);
    try appendEbmlElem(&enc, allocator, ebml.ID_CONTENT_COMPRESSION, comp.items);

    var ces: std.ArrayList(u8) = .empty;
    defer ces.deinit(allocator);
    try appendEbmlElem(&ces, allocator, ebml.ID_CONTENT_ENCODING, enc.items);

    // Zip-bomb: 1 MiB + 1 KiB of 'A' compresses very small
    {
        const tmp_path = "tmp/test_mkv_subs_zipbomb.mkv";
        defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

        const big = try allocator.alloc(u8, 1024 * 1024 + 1024);
        defer allocator.free(big);
        @memset(big, 'A');

        const bomb = try zlibCompressAlloc(allocator, big);
        defer allocator.free(bomb);

        var cluster: std.ArrayList(u8) = .empty;
        defer cluster.deinit(allocator);
        try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 1000, bomb);

        const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
        defer allocator.free(mkv_bytes);
        try writeTempMkv(io, tmp_path, mkv_bytes);

        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try std.testing.expectError(
            error.DecompressedBlockTooLarge,
            native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0),
        );
    }

    // Corrupt zlib block followed by valid zlib block
    {
        const tmp_path = "tmp/test_mkv_subs_corrupt_zlib.mkv";
        defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

        const valid = try zlibCompressAlloc(allocator, "Recovered Cue");
        defer allocator.free(valid);

        var cluster: std.ArrayList(u8) = .empty;
        defer cluster.deinit(allocator);
        try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 1000, "\xFF\xFE\xFD\xFC\xFB");
        try appendBlock(&cluster, allocator, ebml.ID_SIMPLE_BLOCK, 1, 2000, valid);

        const mkv_bytes = try buildSyntheticMkv(allocator, ces.items, cluster.items);
        defer allocator.free(mkv_bytes);
        try writeTempMkv(io, tmp_path, mkv_bytes);

        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try native_subtitles.extractMkvSubtitlesVtt(allocator, io, &aw.writer, tmp_path, 0, 0.0);
        try std.testing.expect(std.mem.indexOf(u8, aw.written(), "00:00:02.000 --> 00:00:05.000\nRecovered Cue\n\n") != null);

        const peek = (try native_subtitles.peekSubtitleSample(allocator, io, tmp_path, 0)) orelse return error.TestFailed;
        defer allocator.free(peek);
        try std.testing.expect(std.mem.indexOf(u8, peek, "Recovered Cue") != null);
    }
}
