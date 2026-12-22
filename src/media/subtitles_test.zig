const std = @import("std");
const subtitles = @import("subtitles.zig");

test "extractSubtitlesVtt native on MKV and MP4" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    // 1. Test native mode on MP4 (mov_text)
    {
        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try subtitles.extractSubtitlesVtt(allocator, io, &aw.writer, "tests/fixtures/subs_movtext.mp4", 2, 0.0, .native);
        const vtt = aw.written();
        try std.testing.expect(std.mem.startsWith(u8, vtt, "WEBVTT\n\n"));
        try std.testing.expect(std.mem.indexOf(u8, vtt, "Hello Synthetic Subtitles!") != null);
    }

    // 2. Test native mode on MKV (SRT track 1, stream 2)
    {
        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        try subtitles.extractSubtitlesVtt(allocator, io, &aw.writer, "tests/fixtures/subs_multi.mkv", 2, 0.0, .native);
        const vtt = aw.written();
        try std.testing.expect(std.mem.startsWith(u8, vtt, "WEBVTT\n\n"));
        try std.testing.expect(std.mem.indexOf(u8, vtt, "Hello Synthetic Subtitles!") != null);
    }

    // 3. Test strict error handling in native mode (invalid stream index fails without falling back)
    {
        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();
        const res = subtitles.extractSubtitlesVtt(allocator, io, &aw.writer, "tests/fixtures/subs_movtext.mp4", 99, 0.0, .native);
        try std.testing.expectError(error.NoSubtitleStreamsFound, res);
    }

    // 4. Test e2e native subtitle extraction on multi-track MKV (SRT SDH stream 3 & ASS stream 4)
    {
        const mkv_path = "tests/fixtures/subs_multi.mkv";

        // Track 2 (Stream 3: English SDH SRT)
        {
            var aw = std.Io.Writer.Allocating.init(allocator);
            defer aw.deinit();
            try subtitles.extractSubtitlesVtt(allocator, io, &aw.writer, mkv_path, 3, 0.0, .native);
            const vtt = aw.written();
            try std.testing.expect(std.mem.startsWith(u8, vtt, "WEBVTT\n\n"));
            try std.testing.expect(std.mem.indexOf(u8, vtt, "-->") != null);
            try std.testing.expect(std.mem.indexOf(u8, vtt, "[MUSIC PLAYING] Hello SDH Subtitles!") != null);
        }

        // Track 3 (Stream 4: Hebrew ASS)
        {
            var aw = std.Io.Writer.Allocating.init(allocator);
            defer aw.deinit();
            try subtitles.extractSubtitlesVtt(allocator, io, &aw.writer, mkv_path, 4, 0.0, .native);
            const vtt = aw.written();
            try std.testing.expect(std.mem.startsWith(u8, vtt, "WEBVTT\n\n"));
            try std.testing.expect(std.mem.indexOf(u8, vtt, "-->") != null);
            try std.testing.expect(std.mem.indexOf(u8, vtt, "ASS: 1.0s to 3.0s") != null);
        }
    }
}
