const std = @import("std");
const db_mod = @import("../../../db/db.zig");
const metadata_mod = @import("../../../db/metadata.zig");
const logging_mod = @import("../../../db/logging.zig");
const session_mod = @import("../../../db/session.zig");
const streamer = @import("../../../media/streamer.zig");
const config_mod = @import("../../../config.zig");
const template_engine = @import("../../../core/template.zig");
const security = @import("../../security.zig");
const utils = @import("../../utils.zig");
const common = @import("common.zig");

const subtitles_js: []const u8 = @embedFile("../../templates/subtitles.js");
const player_js_tmpl: []const u8 = @embedFile("../../templates/player.js");
const stats_js_tmpl: []const u8 = @embedFile("../../templates/stats.js");
const player_html_tmpl: []const u8 = @embedFile("../../templates/player.html");
const player_css: []const u8 = @embedFile("../../templates/player.css");
const stats_css: []const u8 = @embedFile("../../templates/stats.css");

/// Handles the HTML Player page endpoint (/player).
pub fn handlePlayer(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    session_info: session_mod.SessionInfo,
    config: *const config_mod.Config,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
    io: std.Io,
) !void {
    const username = session_info.username;
    const target = request.head.target;
    const movie_id = utils.parseQueryInt(i64, target, "id");
    const episode_id = utils.parseQueryInt(i64, target, "episode_id");

    var res_media = (try common.resolveRequestMedia(request, allocator, database)) orelse return;
    defer res_media.deinit(allocator);

    const c_full_path = try allocator.dupeSentinel(u8, res_media.resolved_path, 0);
    defer allocator.free(c_full_path);

    const media_info = streamer.getMediaInfo(allocator, io, c_full_path, config.media_engine.metadata) catch streamer.MediaInfo{
        .duration = 2799.0,
        .codec_str = "video/mp4; codecs=\"avc1.4d401e, mp4a.40.2\"",
        .audio_tracks = &[_]streamer.AudioTrack{},
        .subtitle_tracks = &[_]streamer.SubtitleTrack{},
    };
    defer media_info.deinit(allocator);

    var json_out: std.ArrayList(u8) = .empty;
    defer json_out.deinit(allocator);
    try json_out.appendSlice(allocator, "[");
    for (media_info.audio_tracks, 0..) |track, i| {
        if (i > 0) try json_out.appendSlice(allocator, ",");

        var safe_label: std.ArrayList(u8) = .empty;
        defer safe_label.deinit(allocator);
        try utils.escapeJsonString(&safe_label, allocator, track.label);

        var safe_codec: std.ArrayList(u8) = .empty;
        defer safe_codec.deinit(allocator);
        try utils.escapeJsonString(&safe_codec, allocator, track.codec);

        const track_str = try std.fmt.allocPrint(allocator, "{{\"id\":{},\"label\":\"{s}\",\"codec\":\"{s}\"}}", .{ track.id, safe_label.items, safe_codec.items });
        defer allocator.free(track_str);
        try json_out.appendSlice(allocator, track_str);
    }
    try json_out.appendSlice(allocator, "]");

    var sub_json_out: std.ArrayList(u8) = .empty;
    defer sub_json_out.deinit(allocator);
    try sub_json_out.appendSlice(allocator, "[");
    for (media_info.subtitle_tracks, 0..) |track, i| {
        if (i > 0) try sub_json_out.appendSlice(allocator, ",");

        var safe_label: std.ArrayList(u8) = .empty;
        defer safe_label.deinit(allocator);
        try utils.escapeJsonString(&safe_label, allocator, track.label);

        var safe_lang: std.ArrayList(u8) = .empty;
        defer safe_lang.deinit(allocator);
        try utils.escapeJsonString(&safe_lang, allocator, track.language);

        const track_str = try std.fmt.allocPrint(allocator, "{{\"id\":{},\"label\":\"{s}\",\"language\":\"{s}\"}}", .{ track.id, safe_label.items, safe_lang.items });
        defer allocator.free(track_str);
        try sub_json_out.appendSlice(allocator, track_str);
    }
    try sub_json_out.appendSlice(allocator, "]");

    const start_opt = utils.parseQueryFloat(target, "start");
    var resume_pos: f64 = 0.0;
    if (start_opt) |s| {
        resume_pos = s;
        if (!std.math.isFinite(resume_pos) or resume_pos < 0.0 or (media_info.duration > 0.0 and (resume_pos >= media_info.duration - utils.WATCHED_END_MARGIN_SECS or resume_pos >= media_info.duration * utils.WATCHED_RATIO))) {
            resume_pos = 0.0;
        }
    } else {
        const saved_pos = if (movie_id != null)
            logging_mod.getPlaybackProgress(database, username, movie_id.?) catch 0.0
        else
            logging_mod.getEpisodePlaybackProgress(database, username, episode_id.?) catch 0.0;
        if (utils.classifyWatchState(saved_pos, media_info.duration) == .in_progress) {
            resume_pos = saved_pos;
        }
    }

    const media_query = if (movie_id != null)
        try std.fmt.allocPrint(allocator, "id={d}", .{movie_id.?})
    else
        try std.fmt.allocPrint(allocator, "episode_id={d}", .{episode_id.?});
    defer allocator.free(media_query);

    var media_title: []const u8 = "Sratim Media";
    var free_title = false;
    defer if (free_title) allocator.free(media_title);

    var return_url: []const u8 = "/";
    var free_return_url = false;
    defer if (free_return_url) allocator.free(return_url);

    var next_episode_json: []const u8 = "null";
    var free_next_episode_json = false;
    defer if (free_next_episode_json) allocator.free(next_episode_json);

    if (movie_id) |mid| {
        return_url = try std.fmt.allocPrint(allocator, "/details?id={d}", .{mid});
        free_return_url = true;
        if (database.catalog) |cat| {
            if (cat.getMovieById(allocator, mid) catch null) |m| {
                defer {
                    var mut = m;
                    mut.deinit(allocator);
                }
                media_title = try allocator.dupe(u8, m.title orelse m.clean_name);
                free_title = true;
            }
        }
    } else if (episode_id) |eid| {
        if (database.catalog) |cat| {
            if (cat.getEpisodeById(allocator, eid) catch null) |ep| {
                defer {
                    var mut = ep;
                    mut.deinit(allocator);
                }
                return_url = try formatEpisodeReturnUrl(allocator, ep.show_id, ep.season, ep.id);
                free_return_url = true;

                var sh_opt = cat.getShowById(allocator, ep.show_id) catch null;
                defer if (sh_opt) |*sh| sh.deinit(allocator);

                if (ep.title) |t| {
                    media_title = try allocator.dupe(u8, t);
                    free_title = true;
                } else if (sh_opt) |sh| {
                    media_title = try std.fmt.allocPrint(allocator, "{s} S{d}E{d}", .{ sh.title, ep.season, ep.episode });
                    free_title = true;
                }

                var next_ep_opt = cat.getNextEpisode(allocator, ep.show_id, ep.id) catch null;
                defer if (next_ep_opt) |*nep| nep.deinit(allocator);

                next_episode_json = try formatNextEpisodeJson(allocator, next_ep_opt, sh_opt);
                free_next_episode_json = true;
            }
        }
    }

    const lan_ip_opt = utils.getLanIp(allocator) catch null;
    const lan_ip = lan_ip_opt orelse "";
    defer if (lan_ip_opt) |ip| allocator.free(ip);

    const streamer_mode = if (config.media_engine.streamer == .native) "native-fmp4" else "ffmpeg";
    const audio_mode = if (config.media_engine.audio_transcoder == .native) "native-aac" else "ffmpeg";

    const now_unix = std.Io.Timestamp.now(io, .real).toSeconds();
    const play_token = if (movie_id) |mid|
        try security.signPlaybackToken(allocator, playback_secret, .movie, mid, now_unix)
    else if (episode_id) |eid|
        try security.signPlaybackToken(allocator, playback_secret, .episode, eid, now_unix)
    else
        try allocator.dupe(u8, "");
    defer allocator.free(play_token);

    const html_content = try generatePlayerHtml(
        allocator,
        media_query,
        media_info.duration,
        media_info.codec_str,
        json_out.items,
        sub_json_out.items,
        resume_pos,
        media_title,
        lan_ip,
        streamer_mode,
        audio_mode,
        return_url,
        session_info.csrf_token[0..],
        play_token,
        next_episode_json,
    );

    try request.respond(html_content, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=utf-8" },
        },
    });
}

fn generatePlayerHtml(
    allocator: std.mem.Allocator,
    media_query: []const u8,
    duration: f64,
    codec_str: []const u8,
    audio_tracks_json: []const u8,
    subtitle_tracks_json: []const u8,
    start_position: f64,
    media_title: []const u8,
    server_lan_ip: []const u8,
    streamer_mode: []const u8,
    audio_transcoder_mode: []const u8,
    return_url: []const u8,
    csrf_token: []const u8,
    play_token: []const u8,
    next_episode_json: []const u8,
) ![]u8 {
    var time_buf: [24]u8 = undefined;
    const time_str = formatPlayerDuration(&time_buf, duration);
    const init_time_str: []const u8 = if (std.math.isFinite(duration) and duration >= 3600.0) "00:00:00" else "0:00";

    var title_escaped: std.ArrayList(u8) = .empty;
    defer title_escaped.deinit(allocator);
    try utils.escapeForJs(&title_escaped, allocator, media_title);

    var title_html: std.ArrayList(u8) = .empty;
    defer title_html.deinit(allocator);
    try utils.escapeHtml(&title_html, allocator, media_title);

    var return_url_escaped: std.ArrayList(u8) = .empty;
    defer return_url_escaped.deinit(allocator);
    try utils.escapeForJs(&return_url_escaped, allocator, return_url);

    var codec_escaped: std.ArrayList(u8) = .empty;
    defer codec_escaped.deinit(allocator);
    try utils.escapeForJs(&codec_escaped, allocator, codec_str);

    const return_url_html = try utils.escapeHtmlAlloc(allocator, return_url);
    defer allocator.free(return_url_html);

    const rendered_js = try template_engine.render(allocator, player_js_tmpl, .{
        .DURATION = duration,
        .MEDIA_QUERY = media_query,
        .CODEC_STR = codec_escaped.items,
        .AUDIO_TRACKS_JSON = audio_tracks_json,
        .SUBTITLE_TRACKS_JSON = subtitle_tracks_json,
        .START_POSITION = start_position,
        .MEDIA_TITLE = title_escaped.items,
        .SERVER_LAN_IP = server_lan_ip,
        .RETURN_URL = return_url_escaped.items,
        .CSRF_TOKEN = csrf_token,
        .PLAY_TOKEN = play_token,
        .NEXT_EPISODE_JSON = next_episode_json,
    });
    defer allocator.free(rendered_js);

    const rendered_stats_js = try template_engine.render(allocator, stats_js_tmpl, .{
        .STREAMER_MODE = streamer_mode,
        .AUDIO_TRANSCODER_MODE = audio_transcoder_mode,
    });
    defer allocator.free(rendered_stats_js);

    return template_engine.render(allocator, player_html_tmpl, .{
        .PLAYER_CSS = player_css,
        .STATS_CSS = stats_css,
        .SUBTITLES_JS = subtitles_js,
        .PLAYER_JS = rendered_js,
        .STATS_JS = rendered_stats_js,
        .INIT_TIME_STR = init_time_str,
        .TIME_STR = time_str,
        .MEDIA_TITLE = title_html.items,
        .RETURN_URL = return_url_html,
        .CSRF_TOKEN = csrf_token,
    });
}

pub fn formatPlayerDuration(buf: []u8, duration: f64) []const u8 {
    const safe_dur_sec: u32 = if (std.math.isFinite(duration) and duration > 0.0)
        @intFromFloat(@min(duration, @as(f64, @floatFromInt(std.math.maxInt(u32)))))
    else
        0;
    const hours = safe_dur_sec / 3600;
    const mins = (safe_dur_sec % 3600) / 60;
    const secs = safe_dur_sec % 60;
    if (hours > 0) {
        return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}:{d:0>2}", .{ hours, mins, secs }) catch "00:00:00";
    }
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ mins, secs }) catch "0:00";
}

test "formatPlayerDuration uses HH:MM:SS for >= 1 hour and M:SS under 1 hour" {
    var buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings("0:00", formatPlayerDuration(&buf, 0.0));
    try std.testing.expectEqualStrings("0:00", formatPlayerDuration(&buf, -12.0));
    try std.testing.expectEqualStrings("0:00", formatPlayerDuration(&buf, std.math.nan(f64)));
    try std.testing.expectEqualStrings("1:05", formatPlayerDuration(&buf, 65.9));
    try std.testing.expectEqualStrings("59:12", formatPlayerDuration(&buf, 3552.0));
    try std.testing.expectEqualStrings("01:00:00", formatPlayerDuration(&buf, 3600.0));
    try std.testing.expectEqualStrings("01:05:09", formatPlayerDuration(&buf, 3909.0));
    try std.testing.expectEqualStrings("02:00:05", formatPlayerDuration(&buf, 7205.0));
}

pub fn formatEpisodeReturnUrl(
    allocator: std.mem.Allocator,
    show_id: i64,
    season: i32,
    episode_id: i64,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "/show?id={d}&season={d}&ep={d}#season-{d}",
        .{ show_id, season, episode_id, season },
    );
}

test "formatEpisodeReturnUrl includes show id, season query, ep id, and season hash" {
    const allocator = std.testing.allocator;

    const s5 = try formatEpisodeReturnUrl(allocator, 42, 5, 307);
    defer allocator.free(s5);
    try std.testing.expectEqualStrings("/show?id=42&season=5&ep=307#season-5", s5);

    const specials = try formatEpisodeReturnUrl(allocator, 42, 0, 12);
    defer allocator.free(specials);
    try std.testing.expectEqualStrings("/show?id=42&season=0&ep=12#season-0", specials);
}

pub fn formatNextEpisodeJson(
    allocator: std.mem.Allocator,
    next_ep_opt: ?db_mod.schema.Episode,
    show_opt: ?db_mod.schema.Show,
) ![]u8 {
    const next_ep = next_ep_opt orelse return try allocator.dupe(u8, "null");
    const raw_title = next_ep.title orelse std.fs.path.basename(next_ep.file_path);

    var ep_art_buf: [48]u8 = undefined;
    var sh_art_buf: [48]u8 = undefined;
    var still_url_buf = std.ArrayList(u8).empty;
    defer still_url_buf.deinit(allocator);

    if (utils.resolveArtworkPath(&ep_art_buf, next_ep.still_path, next_ep.has_thumb, 'e', next_ep.id)) |ep_art| {
        try still_url_buf.appendSlice(allocator, "/images/stills/w300");
        try still_url_buf.appendSlice(allocator, ep_art);
    } else if (show_opt) |sh| {
        if (utils.resolveArtworkPath(&sh_art_buf, sh.poster_path, sh.has_thumb, 's', sh.id)) |sh_art| {
            try still_url_buf.appendSlice(allocator, "/images/posters/w185");
            try still_url_buf.appendSlice(allocator, sh_art);
        }
    }

    var json = std.ArrayList(u8).empty;
    errdefer json.deinit(allocator);

    var num_buf: [128]u8 = undefined;
    try json.appendSlice(allocator, try std.fmt.bufPrint(
        &num_buf,
        "{{\"id\":{d},\"season\":{d},\"episode\":{d},\"title\":\"",
        .{ next_ep.id, next_ep.season, next_ep.episode },
    ));
    try utils.escapeJsonString(&json, allocator, raw_title);
    try json.appendSlice(allocator, "\",\"still_url\":\"");
    try utils.escapeJsonString(&json, allocator, still_url_buf.items);
    try json.appendSlice(allocator, "\"}");

    return json.toOwnedSlice(allocator);
}

test "formatNextEpisodeJson handles null, TMDB still, local thumb, show poster fallback, and escaping" {
    const allocator = std.testing.allocator;
    const thumbnailer = @import("../../../media/native/thumbnailer.zig");

    // null -> "null"
    {
        const s = try formatNextEpisodeJson(allocator, null, null);
        defer allocator.free(s);
        try std.testing.expectEqualStrings("null", s);
    }

    // TMDB still + escaping
    {
        const ep = db_mod.schema.Episode{
            .id = 88,
            .show_id = 10,
            .file_path = "s02e04.mkv",
            .season = 2,
            .episode = 4,
            .title = "The \"Big\" Day <Now>",
            .still_path = "/ep88.jpg",
        };
        const s = try formatNextEpisodeJson(allocator, ep, null);
        defer allocator.free(s);
        try std.testing.expectEqualStrings(
            "{\"id\":88,\"season\":2,\"episode\":4,\"title\":\"The \\\"Big\\\" Day \\u003cNow\\u003e\",\"still_url\":\"/images/stills/w300/ep88.jpg\"}",
            s,
        );
    }

    // Local episode thumb fallback
    {
        const ep = db_mod.schema.Episode{
            .id = 89,
            .show_id = 10,
            .file_path = "shows/S02E05.mkv",
            .season = 2,
            .episode = 5,
            .has_thumb = true,
        };
        const s = try formatNextEpisodeJson(allocator, ep, null);
        defer allocator.free(s);
        const expected = try std.fmt.allocPrint(
            allocator,
            "{{\"id\":89,\"season\":2,\"episode\":5,\"title\":\"S02E05.mkv\",\"still_url\":\"/images/stills/w300/local_e_89_v{d}.jpg\"}}",
            .{thumbnailer.CURRENT_THUMB_VERSION},
        );
        defer allocator.free(expected);
        try std.testing.expectEqualStrings(expected, s);
    }

    // Show poster fallback when episode has no still or local thumb
    {
        const ep = db_mod.schema.Episode{
            .id = 90,
            .show_id = 10,
            .file_path = "S02E06.mkv",
            .season = 2,
            .episode = 6,
            .title = "Fallback Ep",
        };
        const show = db_mod.schema.Show{
            .id = 10,
            .library_id = 1,
            .path = "shows/fb",
            .title = "FB",
            .poster_path = "/sh10.jpg",
        };
        const s = try formatNextEpisodeJson(allocator, ep, show);
        defer allocator.free(s);
        try std.testing.expectEqualStrings(
            "{\"id\":90,\"season\":2,\"episode\":6,\"title\":\"Fallback Ep\",\"still_url\":\"/images/posters/w185/sh10.jpg\"}",
            s,
        );
    }
}
