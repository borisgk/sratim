const std = @import("std");
const native_subtitles = @import("subtitles.zig");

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
