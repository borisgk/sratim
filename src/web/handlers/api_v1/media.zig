const std = @import("std");
const db_mod = @import("../../../db/db.zig");
const session_mod = @import("../../../db/session.zig");
const logging_mod = @import("../../../db/logging.zig");
const common = @import("../player/common.zig");
const streamer = @import("../../../media/streamer.zig");
const config_mod = @import("../../../config.zig");
const security = @import("../../security.zig");
const utils = @import("../../utils.zig");

fn safeRuntimeMinutes(duration_sec: f64) u32 {
    if (!std.math.isFinite(duration_sec) or duration_sec <= 0.0) return 0;
    const mins = duration_sec / 60.0;
    const max_u32: f64 = @floatFromInt(std.math.maxInt(u32));
    return @intFromFloat(@min(mins, max_u32));
}

fn appendAudioTracksJson(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    tracks: []const streamer.AudioTrack,
) !void {
    try out.appendSlice(allocator, "[");
    for (tracks, 0..) |track, i| {
        if (i > 0) try out.appendSlice(allocator, ",");
        const escaped_label = try utils.escapeJsonAlloc(allocator, track.label);
        defer allocator.free(escaped_label);
        const escaped_codec = try utils.escapeJsonAlloc(allocator, track.codec);
        defer allocator.free(escaped_codec);

        const item = try std.fmt.allocPrint(
            allocator,
            "{{\"id\":{d},\"label\":\"{s}\",\"codec\":\"{s}\"}}",
            .{ track.id, escaped_label, escaped_codec },
        );
        defer allocator.free(item);
        try out.appendSlice(allocator, item);
    }
    try out.appendSlice(allocator, "]");
}

pub fn handleGetMovie(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
    io: std.Io,
    session_info: session_mod.SessionInfo,
) !void {
    _ = config;
    if (request.head.method != .GET) {
        try request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{ .status = .method_not_allowed });
        return;
    }

    const movie_id = utils.parseQueryInt(i64, request.head.target, "id") orelse {
        try request.respond("{\"success\":false,\"error\":\"Missing movie id\"}", .{ .status = .bad_request });
        return;
    };

    const cat = database.catalog orelse {
        try request.respond("{\"success\":false,\"error\":\"Catalog not configured\"}", .{ .status = .internal_server_error });
        return;
    };

    const mov_opt = try cat.getMovieById(allocator, movie_id);
    if (mov_opt == null or !mov_opt.?.is_present) {
        try request.respond("{\"success\":false,\"error\":\"Movie not found\"}", .{ .status = .not_found });
        return;
    }
    const mov = mov_opt.?;
    defer {
        var mut = mov;
        mut.deinit(allocator);
    }

    const id = mov.id;
    const library_id = mov.library_id;
    const file_path = mov.file_path;
    const clean_name = mov.clean_name;
    const title_opt = mov.title;
    const overview = mov.overview orelse "";
    var poster_buf: [48]u8 = undefined;
    const poster_path = utils.resolveArtworkPath(&poster_buf, mov.poster_path, mov.has_thumb, 'm', id) orelse "";
    const backdrop_path = mov.backdrop_path orelse "";
    const release_date = mov.release_date orelse "";
    var tmdb_id_buf: [32]u8 = undefined;
    const tmdb_id = if (mov.tmdb_id) |tid| std.fmt.bufPrint(&tmdb_id_buf, "{d}", .{tid}) catch "" else "";

    var duration_sec: f64 = 0.0;
    var runtime: u32 = 0;
    var file_size: u64 = @intCast(@max(0, mov.file_size));
    var audio_tracks_json = std.ArrayList(u8).empty;
    defer audio_tracks_json.deinit(allocator);

    if (mov.duration_sec > 0.0 and mov.audio_tracks_json != null) {
        duration_sec = mov.duration_sec;
        runtime = safeRuntimeMinutes(mov.duration_sec);
        try audio_tracks_json.appendSlice(allocator, mov.audio_tracks_json.?);
    } else if (common.resolveMediaPath(database, allocator, .{ .library_id = library_id, .file_path = file_path }) catch null) |resolved_val| {
        var resolved = resolved_val;
        defer resolved.deinit(allocator);
        if (file_size == 0) {
            if (std.Io.Dir.cwd().statFile(io, resolved.resolved_path, .{}) catch null) |st| {
                file_size = st.size;
            }
        }

        const c_path = allocator.dupeSentinel(u8, resolved.resolved_path, 0) catch null;
        if (c_path) |cp| {
            defer allocator.free(cp);
            if (streamer.getMediaInfoFast(allocator, io, cp) catch null) |media_info| {
                defer media_info.deinit(allocator);
                if (media_info.duration > 0) {
                    duration_sec = media_info.duration;
                    runtime = safeRuntimeMinutes(media_info.duration);
                }
                try appendAudioTracksJson(allocator, &audio_tracks_json, media_info.audio_tracks);
                if (duration_sec > 0.0) {
                    cat.cacheMovieMediaInfo(id, @intCast(file_size), duration_sec, audio_tracks_json.items) catch {};
                    cat.snapshot() catch {};
                }
            }
        }
    }
    if (audio_tracks_json.items.len == 0) {
        try audio_tracks_json.appendSlice(allocator, "[]");
    }

    const display_title = if (title_opt) |t| t else clean_name;
    const resume_pos = logging_mod.getPlaybackProgress(database, session_info.username, movie_id) catch 0.0;

    const now_unix = std.Io.Timestamp.now(io, .real).toSeconds();
    const play_token = try security.signPlaybackToken(allocator, playback_secret, .movie, id, now_unix);
    defer allocator.free(play_token);

    var json = std.ArrayList(u8).empty;
    defer json.deinit(allocator);
    try json.ensureTotalCapacity(allocator, 640 + overview.len + audio_tracks_json.items.len);

    try json.appendSlice(allocator, "{\"success\":true,\"play_token\":\"");
    try utils.escapeJsonString(&json, allocator, play_token);
    try json.print(
        allocator,
        "\",\"play_token_expires_in\":{d},\"movie\":{{\"id\":{d},\"library_id\":{d},\"title\":\"",
        .{ security.PLAY_TOKEN_TTL_SECS, id, library_id },
    );
    try utils.escapeJsonString(&json, allocator, display_title);
    try json.appendSlice(allocator, "\",\"overview\":\"");
    try utils.escapeJsonString(&json, allocator, overview);
    try json.appendSlice(allocator, "\",\"poster_path\":\"");
    try utils.escapeJsonString(&json, allocator, poster_path);
    try json.appendSlice(allocator, "\",\"backdrop_path\":\"");
    try utils.escapeJsonString(&json, allocator, backdrop_path);
    try json.appendSlice(allocator, "\",\"release_date\":\"");
    try utils.escapeJsonString(&json, allocator, release_date);
    try json.appendSlice(allocator, "\",\"tmdb_id\":\"");
    try json.appendSlice(allocator, tmdb_id);
    try json.print(allocator, "\",\"file_size\":{d},\"file_path\":\"", .{file_size});
    try utils.escapeJsonString(&json, allocator, file_path);
    try json.print(
        allocator,
        "\",\"runtime\":{d},\"duration_sec\":{d:.2},\"resume_position\":{d:.1},\"audio_tracks\":",
        .{ runtime, duration_sec, resume_pos },
    );
    try json.appendSlice(allocator, audio_tracks_json.items);
    try json.appendSlice(allocator, "}}");

    try request.respond(json.items, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json" },
        },
    });
}

pub fn handleGetShow(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    io: std.Io,
    session_info: session_mod.SessionInfo,
) !void {
    if (request.head.method != .GET) {
        try request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{ .status = .method_not_allowed });
        return;
    }

    const show_id = utils.parseQueryInt(i64, request.head.target, "id") orelse {
        try request.respond("{\"success\":false,\"error\":\"Missing show id\"}", .{ .status = .bad_request });
        return;
    };

    const cat = database.catalog orelse {
        try request.respond("{\"success\":false,\"error\":\"Catalog not configured\"}", .{ .status = .internal_server_error });
        return;
    };

    const show_opt = try cat.getShowById(allocator, show_id);
    if (show_opt == null or !show_opt.?.is_present) {
        try request.respond("{\"success\":false,\"error\":\"Show not found\"}", .{ .status = .not_found });
        return;
    }
    const show = show_opt.?;
    defer {
        var mut = show;
        mut.deinit(allocator);
    }

    _ = config;
    const probe_files = (utils.parseQueryInt(u8, request.head.target, "probe") orelse 0) == 1;

    const title = show.title;
    const overview = show.overview orelse "";
    var show_poster_buf: [48]u8 = undefined;
    const poster_path = utils.resolveArtworkPath(&show_poster_buf, show.poster_path, show.has_thumb, 's', show_id) orelse "";
    const backdrop_path = show.backdrop_path orelse "";
    const library_id = show.library_id;
    var tmdb_id_buf: [32]u8 = undefined;
    const tmdb_id = if (show.tmdb_id) |tid| std.fmt.bufPrint(&tmdb_id_buf, "{d}", .{tid}) catch "" else "";

    const episodes = try cat.getEpisodesByShow(allocator, show_id);
    defer {
        for (episodes) |*ep| {
            var mut = ep.*;
            mut.deinit(allocator);
        }
        allocator.free(episodes);
    }

    // Single read-lock fetch of all episode resume positions for this user
    var progress_map = std.AutoHashMap(i64, logging_mod.EpisodeProgressInfo).init(allocator);
    defer progress_map.deinit();
    if (logging_mod.getEpisodeProgressForUser(database, allocator, session_info.username) catch null) |prog_list| {
        defer allocator.free(prog_list);
        try progress_map.ensureTotalCapacity(@intCast(prog_list.len));
        for (prog_list) |p| {
            progress_map.putAssumeCapacity(p.episode_id, p);
        }
    }

    var json = std.ArrayList(u8).empty;
    defer json.deinit(allocator);
    try json.ensureTotalCapacity(allocator, episodes.len * 320 + 512);

    try json.print(
        allocator,
        "{{\"success\":true,\"show\":{{\"id\":{d},\"library_id\":{d},\"title\":\"",
        .{ show_id, library_id },
    );
    try utils.escapeJsonString(&json, allocator, title);
    try json.appendSlice(allocator, "\",\"overview\":\"");
    try utils.escapeJsonString(&json, allocator, overview);
    try json.appendSlice(allocator, "\",\"poster_path\":\"");
    try utils.escapeJsonString(&json, allocator, poster_path);
    try json.appendSlice(allocator, "\",\"backdrop_path\":\"");
    try utils.escapeJsonString(&json, allocator, backdrop_path);
    try json.appendSlice(allocator, "\",\"tmdb_id\":\"");
    try json.appendSlice(allocator, tmdb_id);
    try json.appendSlice(allocator, "\",\"episodes\":[");

    // Resolve library base path ONCE only if ?probe=1 was explicitly requested
    var lib_opt = if (probe_files) (cat.getLibraryById(allocator, library_id) catch null) else null;
    defer if (lib_opt) |*l| l.deinit(allocator);

    var newly_cached = false;
    var first_ep = true;
    for (episodes) |ep| {
        if (!ep.is_present) continue;
        if (!first_ep) try json.append(allocator, ',');
        first_ep = false;

        var ep_file_size: u64 = @intCast(@max(0, ep.file_size));
        var ep_runtime: u32 = 0;

        var probed_tracks_json = std.ArrayList(u8).empty;
        defer probed_tracks_json.deinit(allocator);
        var tracks_slice: []const u8 = "null";

        if (ep.duration_sec > 0.0 and ep.audio_tracks_json != null) {
            ep_runtime = safeRuntimeMinutes(ep.duration_sec);
            tracks_slice = ep.audio_tracks_json.?;
        } else if (probe_files and lib_opt != null) {
            if (common.resolveMediaPath(database, allocator, .{ .library_id = lib_opt.?.id, .file_path = ep.file_path }) catch null) |resolved_val| {
                var resolved = resolved_val;
                defer resolved.deinit(allocator);
                if (ep_file_size == 0) {
                    if (std.Io.Dir.cwd().statFile(io, resolved.resolved_path, .{}) catch null) |st| {
                        ep_file_size = st.size;
                    }
                }
                if (allocator.dupeSentinel(u8, resolved.resolved_path, 0) catch null) |cp| {
                    defer allocator.free(cp);
                    if (streamer.getMediaInfoFast(allocator, io, cp) catch null) |media_info| {
                        defer media_info.deinit(allocator);
                        if (media_info.duration > 0) {
                            ep_runtime = safeRuntimeMinutes(media_info.duration);
                        }
                        try appendAudioTracksJson(allocator, &probed_tracks_json, media_info.audio_tracks);
                        if (media_info.duration > 0.0) {
                            cat.cacheEpisodeMediaInfo(ep.id, @intCast(ep_file_size), media_info.duration, probed_tracks_json.items) catch {};
                            newly_cached = true;
                        }
                    }
                }
            }
            if (probed_tracks_json.items.len == 0) {
                try probed_tracks_json.appendSlice(allocator, "[]");
            }
            tracks_slice = probed_tracks_json.items;
        }

        const basename = std.fs.path.basename(ep.file_path);
        const display_title = ep.title orelse basename;
        const display_overview = ep.overview orelse "";
        var ep_still_buf: [48]u8 = undefined;
        const still_path = utils.resolveArtworkPath(&ep_still_buf, ep.still_path, ep.has_thumb, 'e', ep.id) orelse "";
        const prog_opt = progress_map.get(ep.id);
        const ep_resume_pos: f64 = if (prog_opt) |p| p.position else 0.0;
        const ep_duration_sec: f64 = if (ep.duration_sec > 0.0) ep.duration_sec else if (prog_opt) |p| p.duration else 0.0;
        const ep_progress_pct: f64 = if (ep_duration_sec > 0.0)
            std.math.clamp((ep_resume_pos / ep_duration_sec) * 100.0, 0.0, 100.0)
        else
            0.0;
        const ep_watched = (utils.classifyWatchState(ep_resume_pos, ep_duration_sec) == .watched);

        try json.print(
            allocator,
            "{{\"id\":{d},\"season\":{d},\"episode\":{d},\"title\":\"",
            .{ ep.id, ep.season, ep.episode },
        );
        try utils.escapeJsonString(&json, allocator, display_title);
        try json.appendSlice(allocator, "\",\"overview\":\"");
        try utils.escapeJsonString(&json, allocator, display_overview);
        try json.appendSlice(allocator, "\",\"still_path\":\"");
        try utils.escapeJsonString(&json, allocator, still_path);
        try json.print(
            allocator,
            "\",\"file_size\":{d},\"runtime\":{d},\"duration_sec\":{d:.2},\"resume_position\":{d:.1},\"progress_percent\":{d:.1},\"watched\":{s},\"audio_tracks\":",
            .{ ep_file_size, ep_runtime, ep_duration_sec, ep_resume_pos, ep_progress_pct, if (ep_watched) "true" else "false" },
        );
        try json.appendSlice(allocator, tracks_slice);
        try json.append(allocator, '}');
    }

    if (newly_cached) {
        cat.snapshot() catch {};
    }

    try json.appendSlice(allocator, "]}}");

    try request.respond(json.items, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json" },
        },
    });
}

pub fn handleGetEpisode(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
    io: std.Io,
    session_info: session_mod.SessionInfo,
) !void {
    _ = config;
    if (request.head.method != .GET) {
        try request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{ .status = .method_not_allowed });
        return;
    }

    const episode_id = utils.parseQueryInt(i64, request.head.target, "id") orelse {
        try request.respond("{\"success\":false,\"error\":\"Missing episode id\"}", .{ .status = .bad_request });
        return;
    };

    const cat = database.catalog orelse {
        try request.respond("{\"success\":false,\"error\":\"Catalog not configured\"}", .{ .status = .internal_server_error });
        return;
    };

    const ep_opt = try cat.getEpisodeById(allocator, episode_id);
    if (ep_opt == null or !ep_opt.?.is_present) {
        try request.respond("{\"success\":false,\"error\":\"Episode not found\"}", .{ .status = .not_found });
        return;
    }
    var ep = ep_opt.?;
    defer ep.deinit(allocator);

    const sh_opt = try cat.getShowById(allocator, ep.show_id);
    if (sh_opt == null or !sh_opt.?.is_present) {
        try request.respond("{\"success\":false,\"error\":\"Parent show not found\"}", .{ .status = .not_found });
        return;
    }
    var sh = sh_opt.?;
    defer sh.deinit(allocator);

    var ep_file_size: u64 = @intCast(@max(0, ep.file_size));
    var ep_duration_sec: f64 = 0.0;
    var ep_runtime: u32 = 0;
    var ep_audio_tracks_json = std.ArrayList(u8).empty;
    defer ep_audio_tracks_json.deinit(allocator);

    if (ep.duration_sec > 0.0 and ep.audio_tracks_json != null) {
        ep_duration_sec = ep.duration_sec;
        ep_runtime = safeRuntimeMinutes(ep.duration_sec);
        try ep_audio_tracks_json.appendSlice(allocator, ep.audio_tracks_json.?);
    } else if (common.resolveMediaPath(database, allocator, .{ .library_id = sh.library_id, .file_path = ep.file_path }) catch null) |resolved_val| {
        var resolved = resolved_val;
        defer resolved.deinit(allocator);

        if (ep_file_size == 0) {
            if (std.Io.Dir.cwd().statFile(io, resolved.resolved_path, .{}) catch null) |st| {
                ep_file_size = st.size;
            }
        }

        if (allocator.dupeSentinel(u8, resolved.resolved_path, 0) catch null) |cp| {
            defer allocator.free(cp);
            if (streamer.getMediaInfoFast(allocator, io, cp) catch null) |media_info| {
                defer media_info.deinit(allocator);
                if (media_info.duration > 0) {
                    ep_duration_sec = media_info.duration;
                    ep_runtime = safeRuntimeMinutes(media_info.duration);
                }
                try appendAudioTracksJson(allocator, &ep_audio_tracks_json, media_info.audio_tracks);
                if (ep_duration_sec > 0.0) {
                    cat.cacheEpisodeMediaInfo(ep.id, @intCast(ep_file_size), ep_duration_sec, ep_audio_tracks_json.items) catch {};
                    cat.snapshot() catch {};
                }
            }
        }
    }
    if (ep_audio_tracks_json.items.len == 0) {
        try ep_audio_tracks_json.appendSlice(allocator, "[]");
    }

    const basename = std.fs.path.basename(ep.file_path);
    const display_title = ep.title orelse basename;
    const display_overview = ep.overview orelse "";
    var ep_still_buf: [48]u8 = undefined;
    const still_path = utils.resolveArtworkPath(&ep_still_buf, ep.still_path, ep.has_thumb, 'e', ep.id) orelse "";
    const ep_resume_pos = logging_mod.getEpisodePlaybackProgress(database, session_info.username, ep.id) catch 0.0;

    const now_unix = std.Io.Timestamp.now(io, .real).toSeconds();
    const play_token = try security.signPlaybackToken(allocator, playback_secret, .episode, ep.id, now_unix);
    defer allocator.free(play_token);

    var json = std.ArrayList(u8).empty;
    defer json.deinit(allocator);
    try json.ensureTotalCapacity(allocator, 640 + display_overview.len + ep_audio_tracks_json.items.len);

    try json.appendSlice(allocator, "{\"success\":true,\"play_token\":\"");
    try utils.escapeJsonString(&json, allocator, play_token);
    try json.print(
        allocator,
        "\",\"play_token_expires_in\":{d},\"episode\":{{\"id\":{d},\"show_id\":{d},\"library_id\":{d},\"season\":{d},\"episode\":{d},\"title\":\"",
        .{ security.PLAY_TOKEN_TTL_SECS, ep.id, ep.show_id, sh.library_id, ep.season, ep.episode },
    );
    try utils.escapeJsonString(&json, allocator, display_title);
    try json.appendSlice(allocator, "\",\"overview\":\"");
    try utils.escapeJsonString(&json, allocator, display_overview);
    try json.appendSlice(allocator, "\",\"still_path\":\"");
    try utils.escapeJsonString(&json, allocator, still_path);
    try json.print(
        allocator,
        "\",\"file_size\":{d},\"runtime\":{d},\"duration_sec\":{d:.2},\"resume_position\":{d:.1},\"audio_tracks\":",
        .{ ep_file_size, ep_runtime, ep_duration_sec, ep_resume_pos },
    );
    try json.appendSlice(allocator, ep_audio_tracks_json.items);

    var next_ep_opt = cat.getNextEpisode(allocator, ep.show_id, ep.id) catch null;
    defer if (next_ep_opt) |*nep| nep.deinit(allocator);
    if (next_ep_opt) |nep| {
        const next_title = nep.title orelse std.fs.path.basename(nep.file_path);
        var next_still_buf: [48]u8 = undefined;
        const next_still_path = utils.resolveArtworkPath(&next_still_buf, nep.still_path, nep.has_thumb, 'e', nep.id) orelse "";
        try json.print(
            allocator,
            ",\"next_episode\":{{\"id\":{d},\"season\":{d},\"episode\":{d},\"title\":\"",
            .{ nep.id, nep.season, nep.episode },
        );
        try utils.escapeJsonString(&json, allocator, next_title);
        try json.appendSlice(allocator, "\",\"still_path\":\"");
        try utils.escapeJsonString(&json, allocator, next_still_path);
        try json.appendSlice(allocator, "\"}");
    } else {
        try json.appendSlice(allocator, ",\"next_episode\":null");
    }
    try json.appendSlice(allocator, "}}");

    try request.respond(json.items, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json" },
        },
    });
}

/// Handles GET /api/v1/playback-token?id=<movie_id> or ?episode_id=<episode_id> (WEB-01).
pub fn handleGetPlaybackToken(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
    io: std.Io,
) !void {
    if (request.head.method != .GET) {
        try request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{ .status = .method_not_allowed });
        return;
    }

    const cat = database.catalog orelse {
        try request.respond("{\"success\":false,\"error\":\"Catalog not configured\"}", .{ .status = .internal_server_error });
        return;
    };

    const movie_id = utils.parseQueryInt(i64, request.head.target, "id");
    const episode_id = utils.parseQueryInt(i64, request.head.target, "episode_id");
    const now_unix = std.Io.Timestamp.now(io, .real).toSeconds();

    var scope: security.MediaScope = .movie;
    var media_id: i64 = 0;

    if (movie_id) |mid| {
        const mov_opt = try cat.getMovieById(allocator, mid);
        if (mov_opt == null or !mov_opt.?.is_present) {
            try request.respond("{\"success\":false,\"error\":\"Movie not found\"}", .{ .status = .not_found });
            return;
        }
        var mut = mov_opt.?;
        mut.deinit(allocator);
        scope = .movie;
        media_id = mid;
    } else if (episode_id) |eid| {
        const ep_opt = try cat.getEpisodeById(allocator, eid);
        if (ep_opt == null or !ep_opt.?.is_present) {
            try request.respond("{\"success\":false,\"error\":\"Episode not found\"}", .{ .status = .not_found });
            return;
        }
        var mut = ep_opt.?;
        mut.deinit(allocator);
        scope = .episode;
        media_id = eid;
    } else {
        try request.respond("{\"success\":false,\"error\":\"Missing id or episode_id\"}", .{ .status = .bad_request });
        return;
    }

    const play_token = try security.signPlaybackToken(allocator, playback_secret, scope, media_id, now_unix);
    defer allocator.free(play_token);

    const resp_json = try std.fmt.allocPrint(
        allocator,
        "{{\"success\":true,\"play_token\":\"{s}\",\"play_token_expires_in\":{d}}}",
        .{ play_token, security.PLAY_TOKEN_TTL_SECS },
    );
    defer allocator.free(resp_json);

    try request.respond(resp_json, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json" },
        },
    });
}

pub fn handleGetRecentlyWatched(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    session_info: session_mod.SessionInfo,
) !void {
    if (request.head.method != .GET) {
        try request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{ .status = .method_not_allowed });
        return;
    }

    const limit = utils.parseQueryInt(usize, request.head.target, "limit") orelse 20;

    const cat = database.catalog orelse {
        try request.respond("{\"success\":false,\"error\":\"Catalog not configured\"}", .{ .status = .internal_server_error });
        return;
    };

    const recent_items = logging_mod.getRecentlyWatched(database, allocator, session_info.username, limit) catch |err| {
        std.debug.print("Failed to get recently watched: {any}\n", .{err});
        try request.respond("{\"success\":false,\"error\":\"Failed to query recently watched\"}", .{ .status = .internal_server_error });
        return;
    };
    defer allocator.free(recent_items);

    var json_buf = std.ArrayList(u8).empty;
    defer json_buf.deinit(allocator);

    try json_buf.appendSlice(allocator, "{\"success\":true,\"items\":[");

    var first = true;
    for (recent_items) |item| {
        if (item.media_type == .movie) {
            const mov_opt = cat.getMovieById(allocator, item.item_id) catch null;
            if (mov_opt) |mov| {
                defer {
                    var mut = mov;
                    mut.deinit(allocator);
                }
                if (mov.is_present) {
                    if (!first) try json_buf.append(allocator, ',');
                    first = false;

                    const title = mov.title orelse mov.clean_name;
                    var poster_buf: [48]u8 = undefined;
                    const poster = utils.resolveArtworkPath(&poster_buf, mov.poster_path, mov.has_thumb, 'm', item.item_id) orelse "";
                    const backdrop = mov.backdrop_path orelse "";
                    const progress_pct: f64 = if (item.duration > 0.0)
                        std.math.clamp((item.position / item.duration) * 100.0, 0.0, 100.0)
                    else
                        0.0;

                    const escaped_title = try utils.escapeJsonAlloc(allocator, title);
                    defer allocator.free(escaped_title);
                    const escaped_poster = try utils.escapeJsonAlloc(allocator, poster);
                    defer allocator.free(escaped_poster);
                    const escaped_backdrop = try utils.escapeJsonAlloc(allocator, backdrop);
                    defer allocator.free(escaped_backdrop);

                    const entry = try std.fmt.allocPrint(
                        allocator,
                        "{{\"id\":{d},\"type\":\"movie\",\"title\":\"{s}\",\"poster_path\":\"{s}\",\"backdrop_path\":\"{s}\",\"position\":{d:.1},\"duration\":{d:.1},\"progress_percent\":{d:.1},\"updated_at\":{d}}}",
                        .{ item.item_id, escaped_title, escaped_poster, escaped_backdrop, item.position, item.duration, progress_pct, item.updated_at },
                    );
                    defer allocator.free(entry);
                    try json_buf.appendSlice(allocator, entry);
                }
            }
        } else if (item.media_type == .episode) {
            const ep_opt = cat.getEpisodeById(allocator, item.item_id) catch null;
            if (ep_opt) |ep| {
                defer {
                    var mut = ep;
                    mut.deinit(allocator);
                }
                if (ep.is_present) {
                    const sh_opt = cat.getShowById(allocator, ep.show_id) catch null;
                    if (sh_opt) |sh| {
                        defer {
                            var mut_sh = sh;
                            mut_sh.deinit(allocator);
                        }
                        if (sh.is_present) {
                            if (!first) try json_buf.append(allocator, ',');
                            first = false;

                            const show_title = sh.title;
                            const ep_title = ep.title orelse "";
                            // Match Web UI Continue Watching: prefer episode still/thumb, fall back to show poster/thumb
                            var ep_art_buf: [48]u8 = undefined;
                            var sh_art_buf: [48]u8 = undefined;
                            const ep_art = utils.resolveArtworkPath(&ep_art_buf, ep.still_path, ep.has_thumb, 'e', item.item_id);
                            const sh_art = utils.resolveArtworkPath(&sh_art_buf, sh.poster_path, sh.has_thumb, 's', ep.show_id);
                            const poster = ep_art orelse sh_art orelse "";
                            const show_poster = sh_art orelse "";
                            const backdrop = sh.backdrop_path orelse "";
                            const progress_pct: f64 = if (item.duration > 0.0)
                                std.math.clamp((item.position / item.duration) * 100.0, 0.0, 100.0)
                            else
                                0.0;

                            const escaped_show = try utils.escapeJsonAlloc(allocator, show_title);
                            defer allocator.free(escaped_show);
                            const escaped_ep = try utils.escapeJsonAlloc(allocator, ep_title);
                            defer allocator.free(escaped_ep);
                            const escaped_poster = try utils.escapeJsonAlloc(allocator, poster);
                            defer allocator.free(escaped_poster);
                            const escaped_show_poster = try utils.escapeJsonAlloc(allocator, show_poster);
                            defer allocator.free(escaped_show_poster);
                            const escaped_backdrop = try utils.escapeJsonAlloc(allocator, backdrop);
                            defer allocator.free(escaped_backdrop);

                            const entry = try std.fmt.allocPrint(
                                allocator,
                                "{{\"id\":{d},\"type\":\"episode\",\"show_id\":{d},\"show_title\":\"{s}\",\"title\":\"{s}\",\"season\":{d},\"episode\":{d},\"poster_path\":\"{s}\",\"show_poster_path\":\"{s}\",\"backdrop_path\":\"{s}\",\"position\":{d:.1},\"duration\":{d:.1},\"progress_percent\":{d:.1},\"updated_at\":{d}}}",
                                .{ item.item_id, ep.show_id, escaped_show, escaped_ep, ep.season, ep.episode, escaped_poster, escaped_show_poster, escaped_backdrop, item.position, item.duration, progress_pct, item.updated_at },
                            );
                            defer allocator.free(entry);
                            try json_buf.appendSlice(allocator, entry);
                        }
                    }
                }
            }
        }
    }

    try json_buf.appendSlice(allocator, "]}");

    try request.respond(json_buf.items, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json" },
        },
    });
}

test "handleGetShow, handleGetEpisode, and handleGetMovie serialize large numeric fields without buffer overflow" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const test_dir = "tmp/test_api_v1_media_overflow";
    try std.Io.Dir.cwd().createDirPath(testing.io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(testing.io, test_dir) catch {};

    var catalog = db_mod.engine.SratimStorage.init(
        allocator,
        testing.io,
        test_dir ++ "/sratim.json",
        test_dir ++ "/sratim.wal",
        test_dir ++ "/persons",
    );
    defer catalog.deinit();

    var logs = db_mod.logs_engine.LogsStorage.init(
        allocator,
        testing.io,
        test_dir ++ "/logs.json",
        test_dir ++ "/logs.wal",
    );
    defer logs.deinit();

    var database = db_mod.Database{ .catalog = &catalog, .logs = &logs };
    var cfg = config_mod.Config{ .port = 8000 };
    const raw_secret: [32]u8 = @splat(0x42);
    const secret: [security.PLAYBACK_SECRET_HEX_LEN]u8 = std.fmt.bytesToHex(raw_secret, .lower);
    const session_info = session_mod.SessionInfo{
        .username = "alice",
        .is_admin = false,
        .csrf_token = @splat('a'),
    };

    const lib = try catalog.addLibrary("Media", test_dir, .Shows);
    const lib_id = lib.id;

    const movie_id: i64 = 987654321;
    _ = try catalog.addOrUpdateMovie(.{
        .id = movie_id,
        .library_id = lib_id,
        .file_path = "big_movie.mkv",
        .clean_name = "Big Movie",
        .title = "Big Movie",
        .is_present = true,
        .file_size = 42_949_672_960,
        .duration_sec = 9125.75,
        .audio_tracks_json = "[]",
    });

    const show_id: i64 = 123456789;
    _ = try catalog.addOrUpdateShow(.{
        .id = show_id,
        .library_id = lib_id,
        .path = "shows/big",
        .title = "Big Show",
        .is_present = true,
    });

    const ep1_id: i64 = 999888777;
    const ep2_id: i64 = 999888778;
    _ = try catalog.addOrUpdateEpisode(.{
        .id = ep1_id,
        .show_id = show_id,
        .file_path = "s14e05.mkv",
        .season = 14,
        .episode = 5,
        .title = "Overflow Guard",
        .is_present = true,
        .file_size = 12_345_678_901,
        .duration_sec = 3845.75,
        .audio_tracks_json = "[]",
    });
    _ = try catalog.addOrUpdateEpisode(.{
        .id = ep2_id,
        .show_id = show_id,
        .file_path = "s14e06.mkv",
        .season = 14,
        .episode = 6,
        .title = "Next Ep",
        .is_present = true,
        .file_size = 10_000_000_000,
        .duration_sec = 3600.0,
        .audio_tracks_json = "[]",
    });

    try logging_mod.saveEpisodePlaybackProgress(&database, "alice", ep1_id, 1872.4, 3845.75);
    try logging_mod.savePlaybackProgress(&database, "alice", movie_id, 1234.5, 9125.75);

    const extractBody = struct {
        fn get(resp: []const u8) ![]const u8 {
            const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
            try testing.expect(std.mem.startsWith(u8, resp[0..sep], "HTTP/1.1 200 OK\r\n"));
            return resp[sep + 4 ..];
        }
    }.get;

    // 1. handleGetShow
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /api/v1/show?id={d} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{show_id});
        defer allocator.free(raw);
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try handleGetShow(&req, allocator, &database, &cfg, testing.io, session_info);

        const body = try extractBody(out.written());
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
        defer parsed.deinit();
        const eps = parsed.value.object.get("show").?.object.get("episodes").?.array.items;
        try testing.expectEqual(@as(usize, 2), eps.len);
        const ep0 = eps[0].object;
        try testing.expectEqual(@as(i64, 12_345_678_901), ep0.get("file_size").?.integer);
        try testing.expectApproxEqAbs(@as(f64, 3845.75), ep0.get("duration_sec").?.float, 0.01);
        try testing.expectApproxEqAbs(@as(f64, 1872.4), ep0.get("resume_position").?.float, 0.1);
        try testing.expect(ep0.get("progress_percent").?.float > 48.0);
        try testing.expectEqual(false, ep0.get("watched").?.bool);
    }

    // 2. handleGetEpisode
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /api/v1/episode?id={d} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{ep1_id});
        defer allocator.free(raw);
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try handleGetEpisode(&req, allocator, &database, &cfg, &secret, testing.io, session_info);

        const body = try extractBody(out.written());
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("play_token").?.string.len > 0);
        const ep_obj = parsed.value.object.get("episode").?.object;
        try testing.expectEqual(ep1_id, ep_obj.get("id").?.integer);
        try testing.expectEqual(ep2_id, ep_obj.get("next_episode").?.object.get("id").?.integer);
    }

    // 3. handleGetMovie
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /api/v1/movie?id={d} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{movie_id});
        defer allocator.free(raw);
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try handleGetMovie(&req, allocator, &database, &cfg, &secret, testing.io, session_info);

        const body = try extractBody(out.written());
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("play_token").?.string.len > 0);
        const mov_obj = parsed.value.object.get("movie").?.object;
        try testing.expectEqual(movie_id, mov_obj.get("id").?.integer);
        try testing.expectEqual(@as(i64, 42_949_672_960), mov_obj.get("file_size").?.integer);
    }
}
