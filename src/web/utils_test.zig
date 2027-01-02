const std = @import("std");
const utils = @import("utils.zig");
const thumbnailer = @import("../media/native/thumbnailer.zig");

test "parseQueryString and isValidRedirect" {
    const testing = std.testing;
    const alloc = testing.allocator;

    const query_target = "/login?redirect=%2Fdetails%3Fid%3D26";
    const res = utils.parseQueryString(alloc, query_target, "redirect");
    try testing.expect(res != null);
    defer alloc.free(res.?);
    try testing.expectEqualStrings("/details?id=26", res.?);
    try testing.expect(utils.isValidRedirect(res.?));

    try testing.expect(!utils.isValidRedirect("https://evil.com"));
    try testing.expect(!utils.isValidRedirect("//evil.com"));
    try testing.expect(!utils.isValidRedirect("/\\evil.com"));
    try testing.expect(!utils.isValidRedirect(""));
    try testing.expect(utils.isValidRedirect("/"));
    try testing.expect(utils.isValidRedirect("/details?id=26"));
}

test "parseQueryInt robust parsing" {
    const testing = std.testing;
    try testing.expectEqual(@as(?i64, 2183), utils.parseQueryInt(i64, "/details?id=2183%20Watch%20Fiddler%20on%20the%20Roof%20on%20Sratim", "id"));
    try testing.expectEqual(@as(?i64, 2183), utils.parseQueryInt(i64, "/details?id=2183", "id"));
    try testing.expectEqual(@as(?i64, 2183), utils.parseQueryInt(i64, "/details?id=2183&start=0", "id"));
    try testing.expectEqual(@as(?i64, 2183), utils.parseQueryInt(i64, "/details?id=2183#header", "id"));
    try testing.expectEqual(@as(?i64, 2183), utils.parseQueryInt(i64, "/details?id=+2183", "id"));
    try testing.expectEqual(@as(?i64, -2183), utils.parseQueryInt(i64, "/details?id=-2183", "id"));
    try testing.expectEqual(@as(?i64, null), utils.parseQueryInt(i64, "/details?id=abc", "id"));
    try testing.expectEqual(@as(?f64, 42.5), utils.parseQueryFloat("/watch?pos=42.5s", "pos"));
}

test "getLanIp does not crash" {
    const testing = std.testing;
    const ip = try utils.getLanIp(testing.allocator);
    if (ip) |val| {
        defer testing.allocator.free(val);
        try testing.expect(val.len > 0);
        // Verify format is standard dotted IPv4
        var it = std.mem.splitScalar(u8, val, '.');
        var octets: usize = 0;
        while (it.next()) |oct| {
            _ = try std.fmt.parseInt(u8, oct, 10);
            octets += 1;
        }
        try testing.expectEqual(@as(usize, 4), octets);
    }
}

test "getFormValue and urlDecode" {
    const testing = std.testing;
    const alloc = testing.allocator;

    const body = "username=john+doe&password=secret%21%40%23&role=admin";
    const user_raw = utils.getFormValue(body, "username");
    try testing.expect(user_raw != null);
    try testing.expectEqualStrings("john+doe", user_raw.?);

    const user_decoded = try utils.urlDecode(alloc, user_raw.?);
    defer alloc.free(user_decoded);
    try testing.expectEqualStrings("john doe", user_decoded);

    const pass_raw = utils.getFormValue(body, "password");
    try testing.expect(pass_raw != null);
    const pass_decoded = try utils.urlDecode(alloc, pass_raw.?);
    defer alloc.free(pass_decoded);
    try testing.expectEqualStrings("secret!@#", pass_decoded);

    try testing.expect(utils.getFormValue(body, "nonexistent") == null);
}

test "escapeJsonString and escapeJsonAlloc" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);

    try utils.escapeJsonString(&buf, alloc, "Hello \"World\"\nLine 2\tTab\\Backslash\rCarriage");
    try testing.expectEqualStrings("Hello \\\"World\\\"\\nLine 2\\tTab\\\\Backslash\\rCarriage", buf.items);

    // Test escapeJsonAlloc fast path (clean string)
    const clean_res = try utils.escapeJsonAlloc(alloc, "SimpleCleanString123");
    defer alloc.free(clean_res);
    try testing.expectEqualStrings("SimpleCleanString123", clean_res);

    // Test escapeJsonAlloc with escapes
    const esc_res = try utils.escapeJsonAlloc(alloc, "{\"key\": \"val\\n\"}");
    defer alloc.free(esc_res);
    try testing.expectEqualStrings("{\\\"key\\\": \\\"val\\\\n\\\"}", esc_res);

    // Test script breakout and control char escaping (WEB-05)
    const xss_json = try utils.escapeJsonAlloc(alloc, "</script><img src=x>&\x00\x1f");
    defer alloc.free(xss_json);
    try testing.expectEqualStrings("\\u003c/script\\u003e\\u003cimg src=x\\u003e\\u0026\\u0000\\u001f", xss_json);

    // Test JS-in-HTML-attribute escaping (WEB-05)
    const attr_js = try utils.escapeJsAttrAlloc(alloc, "Ocean's \"11\" </script>");
    defer alloc.free(attr_js);
    try testing.expect(std.mem.indexOf(u8, attr_js, "\"") == null);
    try testing.expect(std.mem.indexOf(u8, attr_js, "<") == null);
    try testing.expect(std.mem.indexOf(u8, attr_js, "\\&#39;") != null);
}

test "isValidTmdbCacheRelPath and writeFileAtomic (WEB-07, WEB-09)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    try testing.expect(utils.isValidTmdbCacheRelPath("posters/w185/abc_123.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("backdrops/original/xyz-9.png"));
    try testing.expect(utils.isValidTmdbCacheRelPath("profiles/w342/p1.webp"));

    try testing.expect(!utils.isValidTmdbCacheRelPath(""));
    try testing.expect(!utils.isValidTmdbCacheRelPath("../sratim.json"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("posters/w185/a?b=1.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("posters/w185/a#frag.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("evil/w185/a.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("posters/w999/a.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("posters/w185/sub/a.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("posters/w185/.hidden"));

    const test_dir = "tmp/test_atomic_write";
    try std.Io.Dir.cwd().createDirPath(testing.io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(testing.io, test_dir) catch {};

    try utils.writeFileAtomic(std.Io.Dir.cwd(), testing.io, alloc, test_dir ++ "/img.jpg", "jpeg-bytes");
    const got = try std.Io.Dir.cwd().readFileAlloc(testing.io, test_dir ++ "/img.jpg", alloc, std.Io.Limit.limited(1024));
    defer alloc.free(got);
    try testing.expectEqualStrings("jpeg-bytes", got);
}

test "escapeHtml with clean and special characters" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);

    try utils.escapeHtml(&buf, alloc, "<b>\"Tom & Jerry's\" Movie</b>");
    try testing.expectEqualStrings("&lt;b&gt;&quot;Tom &amp; Jerry&#39;s&quot; Movie&lt;/b&gt;", buf.items);

    buf.clearRetainingCapacity();
    try utils.escapeHtml(&buf, alloc, "Clean Movie Title 2024");
    try testing.expectEqualStrings("Clean Movie Title 2024", buf.items);
}

test "writePercentEncoded and writePercentEncodedQueryParam" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);

    try utils.writePercentEncoded(&buf, alloc, "/movies/Star Wars #1?.mkv");
    try testing.expectEqualStrings("/movies/Star%20Wars%20%231%3F.mkv", buf.items);

    buf.clearRetainingCapacity();
    try utils.writePercentEncodedQueryParam(&buf, alloc, "foo=bar&baz=1/2");
    try testing.expectEqualStrings("foo%3Dbar%26baz%3D1%2F2", buf.items);
}

test "escapeForJs" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);

    try utils.escapeForJs(&buf, alloc, "alert('Hello \"<script>\" & \\')\n");
    try testing.expectEqualStrings("alert(\\'Hello \\\"\\u003cscript\\u003e\\\" & \\\\\\')\\n", buf.items);
}

test "isVideoFile case insensitivity" {
    const testing = std.testing;
    try testing.expect(utils.isVideoFile("movie.mkv"));
    try testing.expect(utils.isVideoFile("movie.MKV"));
    try testing.expect(utils.isVideoFile("video.mp4"));
    try testing.expect(utils.isVideoFile("video.MP4"));
    try testing.expect(utils.isVideoFile("video.m4v"));
    try testing.expect(utils.isVideoFile("video.M4V"));
    try testing.expect(utils.isVideoFile("clip.avi"));
    try testing.expect(utils.isVideoFile("clip.AVI"));
    try testing.expect(utils.isVideoFile("stream.ts"));
    try testing.expect(utils.isVideoFile("web.webm"));
    try testing.expect(utils.isVideoFile("film.mov"));
    try testing.expect(utils.isVideoFile("film.MOV"));

    try testing.expect(!utils.isVideoFile("subtitle.srt"));
    try testing.expect(!utils.isVideoFile("poster.jpg"));
    try testing.expect(!utils.isVideoFile("movie.mkv.bak"));
    try testing.expect(!utils.isVideoFile("mkv"));
    try testing.expect(!utils.isVideoFile(""));
}

test "urlDecode fast path and hex edge cases" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // Fast path: clean string
    const res1 = try utils.urlDecode(alloc, "CleanStringWithoutAnyEncoding");
    defer alloc.free(res1);
    try testing.expectEqualStrings("CleanStringWithoutAnyEncoding", res1);

    // Lowercase hex decoding
    const res2 = try utils.urlDecode(alloc, "%2fpath%20to%20file");
    defer alloc.free(res2);
    try testing.expectEqualStrings("/path to file", res2);

    // Plus decoding
    const res3 = try utils.urlDecode(alloc, "one+two+three");
    defer alloc.free(res3);
    try testing.expectEqualStrings("one two three", res3);
}

test "parseQueryString with fragment" {
    const testing = std.testing;
    const alloc = testing.allocator;

    const res = utils.parseQueryString(alloc, "/search?q=hello%20world&page=2#section", "q");
    try testing.expect(res != null);
    defer alloc.free(res.?);
    try testing.expectEqualStrings("hello world", res.?);

    const res2 = utils.parseQueryString(alloc, "/search?q=hello%20world&page=2#section", "page");
    try testing.expect(res2 != null);
    defer alloc.free(res2.?);
    try testing.expectEqualStrings("2", res2.?);
}

test "recently-watched limit query param and progress percent" {
    const testing = std.testing;
    const alloc = testing.allocator;

    const limit1 = utils.parseQueryInt(usize, "/api/v1/recently-watched?limit=15", "limit") orelse 20;
    try testing.expectEqual(@as(usize, 15), limit1);

    const limit2 = utils.parseQueryInt(usize, "/api/v1/recently-watched", "limit") orelse 20;
    try testing.expectEqual(@as(usize, 20), limit2);

    const limit3 = utils.parseQueryInt(usize, "/api/v1/recently-watched?other=1", "limit") orelse 20;
    try testing.expectEqual(@as(usize, 20), limit3);

    // Test progress calculation and clamping
    const calcProgress = struct {
        fn run(pos: f64, dur: f64) f64 {
            if (dur > 0.0) {
                return std.math.clamp((pos / dur) * 100.0, 0.0, 100.0);
            }
            return 0.0;
        }
    }.run;

    try testing.expectApproxEqAbs(@as(f64, 38.5), calcProgress(3420.5, 8880.0), 0.1);
    try testing.expectApproxEqAbs(@as(f64, 62.08), calcProgress(745.0, 1200.0), 0.1);
    try testing.expectEqual(@as(f64, 0.0), calcProgress(10.0, 0.0));
    try testing.expectEqual(@as(f64, 100.0), calcProgress(500.0, 100.0));
    try testing.expectEqual(@as(f64, 0.0), calcProgress(-5.0, 100.0));

    // Test JSON serialization of a movie item
    const escaped_title = try utils.escapeJsonAlloc(alloc, "Test \"Movie\"");
    defer alloc.free(escaped_title);

    const movie_json = try std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"type\":\"movie\",\"title\":\"{s}\",\"poster_path\":\"{s}\",\"backdrop_path\":\"{s}\",\"position\":{d:.1},\"duration\":{d:.1},\"progress_percent\":{d:.1},\"updated_at\":{d}}}",
        .{ 42, escaped_title, "/p.jpg", "/b.jpg", 100.5, 200.0, 50.25, 1700000000 },
    );
    defer alloc.free(movie_json);

    // Verify it parses as valid JSON
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, movie_json, .{});
    defer parsed.deinit();
    try testing.expect(parsed.value.object.get("id").?.integer == 42);
    try testing.expectEqualStrings("Test \"Movie\"", parsed.value.object.get("title").?.string);
    try testing.expectEqualStrings("movie", parsed.value.object.get("type").?.string);

    // Test JSON serialization of an episode item with show_poster_path
    const escaped_show = try utils.escapeJsonAlloc(alloc, "Test Show");
    defer alloc.free(escaped_show);
    const escaped_ep = try utils.escapeJsonAlloc(alloc, "Pilot");
    defer alloc.free(escaped_ep);
    const escaped_poster = try utils.escapeJsonAlloc(alloc, "/show_poster.jpg");
    defer alloc.free(escaped_poster);
    const escaped_show_poster = try utils.escapeJsonAlloc(alloc, "/show_poster.jpg");
    defer alloc.free(escaped_show_poster);
    const escaped_backdrop = try utils.escapeJsonAlloc(alloc, "/show_backdrop.jpg");
    defer alloc.free(escaped_backdrop);

    const episode_json = try std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"type\":\"episode\",\"show_id\":{d},\"show_title\":\"{s}\",\"title\":\"{s}\",\"season\":{d},\"episode\":{d},\"poster_path\":\"{s}\",\"show_poster_path\":\"{s}\",\"backdrop_path\":\"{s}\",\"position\":{d:.1},\"duration\":{d:.1},\"progress_percent\":{d:.1},\"updated_at\":{d}}}",
        .{ 233827, 10, escaped_show, escaped_ep, 1, 1, escaped_poster, escaped_show_poster, escaped_backdrop, 745.0, 1200.0, 62.0, 1700651200 },
    );
    defer alloc.free(episode_json);

    const parsed_ep = try std.json.parseFromSlice(std.json.Value, alloc, episode_json, .{});
    defer parsed_ep.deinit();
    try testing.expect(parsed_ep.value.object.get("id").?.integer == 233827);
    try testing.expect(parsed_ep.value.object.get("show_id").?.integer == 10);
    try testing.expectEqualStrings("Test Show", parsed_ep.value.object.get("show_title").?.string);
    try testing.expectEqualStrings("/show_poster.jpg", parsed_ep.value.object.get("show_poster_path").?.string);
    try testing.expectEqualStrings("/show_poster.jpg", parsed_ep.value.object.get("poster_path").?.string);

    // Test movie and episode detail JSON payloads containing resume_position and audio_tracks
    var audio_json_buf = std.ArrayList(u8).empty;
    defer audio_json_buf.deinit(alloc);
    const escaped_label1 = try utils.escapeJsonAlloc(alloc, "Russian (\"Dubbed\")");
    defer alloc.free(escaped_label1);
    const escaped_codec1 = try utils.escapeJsonAlloc(alloc, "AC-3");
    defer alloc.free(escaped_codec1);
    const tracks_str = try std.fmt.allocPrint(
        alloc,
        "[{{\"id\":{d},\"label\":\"{s}\",\"codec\":\"{s}\"}},{{\"id\":{d},\"label\":\"{s}\",\"codec\":\"{s}\"}}]",
        .{ 1, escaped_label1, escaped_codec1, 2, "English", "DTS" },
    );
    defer alloc.free(tracks_str);
    try audio_json_buf.appendSlice(alloc, tracks_str);

    const movie_detail_json = try std.fmt.allocPrint(
        alloc,
        "{{\"success\":true,\"movie\":{{\"id\":{d},\"library_id\":{d},\"title\":\"{s}\",\"overview\":\"{s}\",\"poster_path\":\"{s}\",\"backdrop_path\":\"{s}\",\"release_date\":\"{s}\",\"tmdb_id\":\"{s}\",\"file_size\":{d},\"file_path\":\"{s}\",\"runtime\":{d},\"duration_sec\":{d:.2},\"resume_position\":{d:.1},\"audio_tracks\":{s}}}}}",
        .{ 42, 1, "Movie Title", "Overview", "/p.jpg", "/b.jpg", "2024-01-01", "123", 1000, "/file.mkv", 120, 7205.5, 3420.5, audio_json_buf.items },
    );
    defer alloc.free(movie_detail_json);

    const parsed_movie_detail = try std.json.parseFromSlice(std.json.Value, alloc, movie_detail_json, .{});
    defer parsed_movie_detail.deinit();
    const movie_obj = parsed_movie_detail.value.object.get("movie").?.object;
    try testing.expectApproxEqAbs(@as(f64, 7205.5), movie_obj.get("duration_sec").?.float, 0.05);
    try testing.expectApproxEqAbs(@as(f64, 3420.5), movie_obj.get("resume_position").?.float, 0.1);
    const movie_tracks = movie_obj.get("audio_tracks").?.array.items;
    try testing.expectEqual(@as(usize, 2), movie_tracks.len);
    try testing.expectEqual(@as(i64, 1), movie_tracks[0].object.get("id").?.integer);
    try testing.expectEqualStrings("Russian (\"Dubbed\")", movie_tracks[0].object.get("label").?.string);
    try testing.expectEqualStrings("AC-3", movie_tracks[0].object.get("codec").?.string);

    // Unprobed episode in GET /api/v1/show emits audio_tracks: null
    const show_ep_unprobed_json = try std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"season\":{d},\"episode\":{d},\"title\":\"{s}\",\"overview\":\"{s}\",\"still_path\":\"{s}\",\"file_size\":{d},\"runtime\":{d},\"resume_position\":{d:.1},\"audio_tracks\":{s}}}",
        .{ 233827, 1, 1, "Pilot", "Overview", "/s.jpg", 1000, 0, 745.0, "null" },
    );
    defer alloc.free(show_ep_unprobed_json);

    const parsed_unprobed = try std.json.parseFromSlice(std.json.Value, alloc, show_ep_unprobed_json, .{});
    defer parsed_unprobed.deinit();
    try testing.expectApproxEqAbs(@as(f64, 745.0), parsed_unprobed.value.object.get("resume_position").?.float, 0.1);
    try testing.expect(parsed_unprobed.value.object.get("audio_tracks").? == .null);

    // GET /api/v1/episode?id=... single-episode payload
    const single_ep_json = try std.fmt.allocPrint(
        alloc,
        "{{\"success\":true,\"episode\":{{\"id\":{d},\"show_id\":{d},\"library_id\":{d},\"season\":{d},\"episode\":{d},\"title\":\"{s}\",\"overview\":\"{s}\",\"still_path\":\"{s}\",\"file_size\":{d},\"runtime\":{d},\"duration_sec\":{d:.2},\"resume_position\":{d:.1},\"audio_tracks\":{s}}}}}",
        .{ 233827, 10, 2, 14, 5, "Danger Zone", "Overview", "/s.jpg", 1948251136, 43, 2584.42, 612.5, audio_json_buf.items },
    );
    defer alloc.free(single_ep_json);

    const parsed_single_ep = try std.json.parseFromSlice(std.json.Value, alloc, single_ep_json, .{});
    defer parsed_single_ep.deinit();
    const ep_obj = parsed_single_ep.value.object.get("episode").?.object;
    try testing.expectEqual(@as(i64, 233827), ep_obj.get("id").?.integer);
    try testing.expectEqual(@as(i64, 10), ep_obj.get("show_id").?.integer);
    try testing.expectEqual(@as(i64, 2), ep_obj.get("library_id").?.integer);
    try testing.expectApproxEqAbs(@as(f64, 2584.42), ep_obj.get("duration_sec").?.float, 0.05);
    try testing.expectEqual(@as(usize, 2), ep_obj.get("audio_tracks").?.array.items.len);

    // Verify optional ?probe=1 query flag parsing
    try testing.expectEqual(@as(u8, 1), utils.parseQueryInt(u8, "/api/v1/show?id=10&probe=1", "probe") orelse 0);
    try testing.expectEqual(@as(u8, 0), utils.parseQueryInt(u8, "/api/v1/show?id=10", "probe") orelse 0);
}

test "parseLocalThumbFilename, resolveArtworkPath, and appendArtworkSrc" {
    const testing = std.testing;

    const m_ref = utils.parseLocalThumbFilename("local_m_1_v7.jpg").?;
    try testing.expectEqual(@as(u8, 'm'), m_ref.prefix);
    try testing.expectEqual(@as(i64, 1), m_ref.id);
    try testing.expectEqual(@as(u8, 7), m_ref.version);

    const e_ref = utils.parseLocalThumbFilename("local_e_42_v7.jpg").?;
    try testing.expectEqual(@as(u8, 'e'), e_ref.prefix);
    try testing.expectEqual(@as(i64, 42), e_ref.id);
    try testing.expectEqual(@as(u8, 7), e_ref.version);

    const s_ref = utils.parseLocalThumbFilename("local_s_999999_v12.jpg").?;
    try testing.expectEqual(@as(u8, 's'), s_ref.prefix);
    try testing.expectEqual(@as(i64, 999999), s_ref.id);
    try testing.expectEqual(@as(u8, 12), s_ref.version);

    try testing.expect(utils.parseLocalThumbFilename("") == null);
    try testing.expect(utils.parseLocalThumbFilename("m_1.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_m__v7.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_m_1.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_m_1_v.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_x_1_v7.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("../local_m_1_v7.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_m_1_v7.png") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_m_12a_v7.jpg") == null);
    try testing.expect(utils.parseLocalThumbFilename("local_m_1_v7.jpg/foo") == null);

    // Local virtual filenames pass standard /images/{category}/{size}/{filename} validation
    try testing.expect(utils.isValidTmdbCacheRelPath("posters/w185/local_m_7_v7.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("backdrops/original/local_e_12_v7.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("stills/w300/local_e_12_v7.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("backdrops/w300/local_e_12_v7.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("backdrops/w780/local_e_12_v7.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("backdrops/w1280/local_e_12_v7.jpg"));
    try testing.expect(utils.isValidTmdbCacheRelPath("stills/w92/local_e_12_v7.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("other/w300/local_e_12_v7.jpg"));
    try testing.expect(!utils.isValidTmdbCacheRelPath("stills/w999/local_e_12_v7.jpg"));

    var buf: [48]u8 = undefined;
    var expected_buf: [48]u8 = undefined;
    // TMDb path always supersedes local thumb
    try testing.expectEqualStrings("/tmdb.jpg", utils.resolveArtworkPath(&buf, "/tmdb.jpg", true, 'm', 7).?);
    // Fallback to versioned local virtual path when TMDb path is null or empty
    try testing.expectEqualStrings(
        try std.fmt.bufPrint(&expected_buf, "/local_m_7_v{d}.jpg", .{thumbnailer.CURRENT_THUMB_VERSION}),
        utils.resolveArtworkPath(&buf, null, true, 'm', 7).?,
    );
    try testing.expectEqualStrings(
        try std.fmt.bufPrint(&expected_buf, "/local_e_12_v{d}.jpg", .{thumbnailer.CURRENT_THUMB_VERSION}),
        utils.resolveArtworkPath(&buf, "", true, 'e', 12).?,
    );
    try testing.expectEqualStrings(
        try std.fmt.bufPrint(&expected_buf, "/local_s_3_v{d}.jpg", .{thumbnailer.CURRENT_THUMB_VERSION}),
        utils.resolveArtworkPath(&buf, null, true, 's', 3).?,
    );
    // Null when neither TMDb path nor local thumb exists
    try testing.expect(utils.resolveArtworkPath(&buf, null, false, 'm', 7) == null);

    var src_buf = std.ArrayList(u8).empty;
    defer src_buf.deinit(testing.allocator);
    try utils.appendArtworkSrc(&src_buf, testing.allocator, "/images/posters/w185", "/local_m_7_v7.jpg");
    try testing.expectEqualStrings("/images/posters/w185/local_m_7_v7.jpg", src_buf.items);
}

test "classifyWatchState and formatTimestamp" {
    const testing = std.testing;

    try testing.expectEqual(utils.WatchState.unwatched, utils.classifyWatchState(0.0, 1800.0));
    try testing.expectEqual(utils.WatchState.unwatched, utils.classifyWatchState(5.0, 1800.0));
    try testing.expectEqual(utils.WatchState.unwatched, utils.classifyWatchState(10.0, 1800.0));
    try testing.expectEqual(utils.WatchState.unwatched, utils.classifyWatchState(-1.0, 1800.0));
    try testing.expectEqual(utils.WatchState.unwatched, utils.classifyWatchState(std.math.nan(f64), 1800.0));

    try testing.expectEqual(utils.WatchState.in_progress, utils.classifyWatchState(10.1, 1000.0));
    try testing.expectEqual(utils.WatchState.in_progress, utils.classifyWatchState(500.0, 0.0));
    try testing.expectEqual(utils.WatchState.in_progress, utils.classifyWatchState(949.9, 1000.0));

    try testing.expectEqual(utils.WatchState.watched, utils.classifyWatchState(950.0, 1000.0));
    try testing.expectEqual(utils.WatchState.watched, utils.classifyWatchState(1000.0, 1000.0));
    try testing.expectEqual(utils.WatchState.watched, utils.classifyWatchState(58.0, 60.0));

    var buf: [24]u8 = undefined;
    try testing.expectEqualStrings("0:00", utils.formatTimestamp(&buf, 0.0));
    try testing.expectEqualStrings("0:00", utils.formatTimestamp(&buf, -5.0));
    try testing.expectEqualStrings("0:00", utils.formatTimestamp(&buf, std.math.nan(f64)));
    try testing.expectEqualStrings("1:05", utils.formatTimestamp(&buf, 65.9));
    try testing.expectEqualStrings("14:32", utils.formatTimestamp(&buf, 872.4));
    try testing.expectEqualStrings("1:05:09", utils.formatTimestamp(&buf, 3909.0));
}

test "acceptsGzip and gzipCompressAlloc roundtrip" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const checkAccepts = struct {
        fn run(a: std.mem.Allocator, raw: []const u8) !bool {
            var in_reader = std.Io.Reader.fixed(raw);
            var out = std.Io.Writer.Allocating.init(a);
            defer out.deinit();
            var srv = std.http.Server.init(&in_reader, &out.writer);
            var req = try srv.receiveHead();
            return utils.acceptsGzip(&req);
        }
    }.run;

    try testing.expect(try checkAccepts(allocator, "GET / HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: gzip, deflate, br\r\n\r\n"));
    try testing.expect(try checkAccepts(allocator, "GET / HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: br, GZIP;q=0.8\r\n\r\n"));
    try testing.expect(!try checkAccepts(allocator, "GET / HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: br, gzip;q=0\r\n\r\n"));
    try testing.expect(!try checkAccepts(allocator, "GET / HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: gzip;q=0.000\r\n\r\n"));
    try testing.expect(!try checkAccepts(allocator, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"));

    var sample_list = std.ArrayList(u8).empty;
    defer sample_list.deinit(allocator);
    for (0..64) |_| {
        try sample_list.appendSlice(allocator, "body { color: #fff; background: #030308; } ");
    }
    const sample = sample_list.items;
    const gz = try utils.gzipCompressAlloc(allocator, sample);
    defer allocator.free(gz);
    try testing.expect(gz.len >= 18);
    try testing.expectEqual(@as(u8, 0x1f), gz[0]);
    try testing.expectEqual(@as(u8, 0x8b), gz[1]);
    try testing.expect(gz.len < sample.len);

    var gz_in = std.Io.Reader.fixed(gz);
    const window_buf = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window_buf);
    const decomp = try allocator.create(std.compress.flate.Decompress);
    defer allocator.destroy(decomp);
    decomp.* = std.compress.flate.Decompress.init(&gz_in, .gzip, window_buf);
    const inflated = try decomp.reader.allocRemaining(allocator, .limited(64 * 1024));
    defer allocator.free(inflated);
    try testing.expectEqualStrings(sample, inflated);
}


