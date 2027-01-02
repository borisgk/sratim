const std = @import("std");
const template_engine = @import("../../core/template.zig");
const db_mod = @import("../../db/db.zig");
const library_mod = @import("../../db/library.zig");
const logging_mod = @import("../../db/logging.zig");
const metadata_db = @import("../../db/metadata.zig");
const cards = @import("cards.zig");
const utils = @import("../utils.zig");
const build_options = @import("build_options");

const static_handler = @import("../handlers/static.zig");

pub fn generateLibraryContentHtml(
    allocator: std.mem.Allocator,
    io: std.Io,
    database: *db_mod.Database,
    library_id: i64,
    username: []const u8,
    is_admin: bool,
    csrf_token: []const u8,
) !?[]u8 {
    _ = io;
    const lib_opt = try library_mod.getLibraryById(database, allocator, library_id);
    if (lib_opt == null) return null;

    const lib = lib_opt.?;
    defer {
        allocator.free(lib.name);
        allocator.free(lib.path);
        allocator.free(lib.metadata_language);
        if (lib.ignore_patterns) |pat| allocator.free(pat);
    }

    const rescan_btn_html = if (is_admin)
        try std.fmt.allocPrint(allocator,
            \\<button id="rescan-lib-btn" class="lib-nav-pill rescan" data-id="{d}">
            \\    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="16" height="16">
            \\        <path d="M21.5 2v6h-6M2.14 15.57a10 10 0 1 0 2.83-9.57l5.53 5.53" stroke-linecap="round" stroke-linejoin="round"/>
            \\    </svg>
            \\    Rescan Library
            \\</button>
        , .{lib.id})
    else
        "";
    defer if (is_admin) allocator.free(rescan_btn_html);

    const rename_btn_html = if (is_admin)
        try std.fmt.allocPrint(allocator,
            \\<button id="open-rename-lib-btn" class="rename-lib-btn" data-id="{d}" title="Rename Library" aria-label="Rename Library">
            \\    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="18" height="18">
            \\        <path d="M11 4H4a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"/>
            \\        <path d="M18.5 2.5a2.121 2.121 0 0 1 3 3L12 15l-4 1 1-4 9.5-9.5z"/>
            \\    </svg>
            \\</button>
        , .{lib.id})
    else
        "";
    defer if (is_admin) allocator.free(rename_btn_html);

    const delete_btn_html = if (is_admin)
        try std.fmt.allocPrint(allocator,
            \\<button id="open-delete-lib-btn" class="delete-lib-btn" data-id="{d}" title="Delete Library" aria-label="Delete Library">
            \\    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="18" height="18">
            \\        <polyline points="3 6 5 6 21 6"></polyline>
            \\        <path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6m3 0V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"></path>
            \\        <line x1="10" y1="11" x2="10" y2="17"></line>
            \\        <line x1="14" y1="11" x2="14" y2="17"></line>
            \\    </svg>
            \\</button>
        , .{lib.id})
    else
        "";
    defer if (is_admin) allocator.free(delete_btn_html);

    const progress_list = logging_mod.getProgressForUser(database, allocator, username) catch &[_]logging_mod.ProgressInfo{};
    defer allocator.free(progress_list);

    var cards_buf = std.ArrayList(u8).empty;
    defer cards_buf.deinit(allocator);

    const cat = database.catalog orelse return null;

    var lib_stats_map = try cat.getLibraryStatsMap(allocator);
    defer lib_stats_map.deinit();
    const st: db_mod.engine.media_mod.LibraryStats = lib_stats_map.get(lib.id) orelse .{};
    var stats_buf: [128]u8 = undefined;
    const stats_str = switch (lib.lib_type) {
        .Movies => std.fmt.bufPrint(&stats_buf, "{d} {s}", .{ st.movies, if (st.movies == 1) "movie" else "movies" }) catch "",
        .Shows => std.fmt.bufPrint(&stats_buf, "{d} {s} · {d} {s} · {d} {s}", .{
            st.shows,
            if (st.shows == 1) "show" else "shows",
            st.seasons,
            if (st.seasons == 1) "season" else "seasons",
            st.episodes,
            if (st.episodes == 1) "ep" else "eps",
        }) catch "",
        .Other => std.fmt.bufPrint(&stats_buf, "{d} {s}", .{ st.movies, if (st.movies == 1) "asset" else "assets" }) catch "",
    };

    const search_placeholder = switch (lib.lib_type) {
        .Shows => "Search shows...",
        .Movies => "Search movies, actors, directors...",
        .Other => "Search assets...",
    };
    const no_results_text = switch (lib.lib_type) {
        .Shows => "No shows found matching your search.",
        .Movies => "No movies found matching your search.",
        .Other => "No items found matching your search.",
    };

    if (lib.lib_type == .Shows) {
        const shows = try cat.getShowsByLibrary(allocator, lib.id);
        defer {
            for (shows) |*s| {
                var mut = s.*;
                mut.deinit(allocator);
            }
            allocator.free(shows);
        }

        for (shows, 0..) |s, idx| {
            const prio: cards.ImagePriority = if (idx == 0) .high else if (idx < 6) .eager else .lazy;
            var poster_buf: [48]u8 = undefined;
            const resolved_poster = utils.resolveArtworkPath(&poster_buf, s.poster_path, s.has_thumb, 's', s.id);
            try cards.appendShowCard(&cards_buf, allocator, s.id, s.title, resolved_poster, s.tmdb_id, is_admin, prio);
        }
    } else {
        var cast_names_map = metadata_db.getMoviePeopleNamesMap(database, allocator) catch null;
        defer if (cast_names_map) |*map| {
            var it = map.iterator();
            while (it.next()) |e| {
                allocator.free(e.value_ptr.*);
            }
            map.deinit();
        };

        const all_movies = try cat.getMoviesByLibrary(allocator, lib.id);
        defer {
            for (all_movies) |*m| {
                var mut = m.*;
                mut.deinit(allocator);
            }
            allocator.free(all_movies);
        }

        for (all_movies, 0..) |m, idx| {
            const prio: cards.ImagePriority = if (idx == 0) .high else if (idx < 6) .eager else .lazy;
            var progress_pct: ?f64 = null;
            for (progress_list) |item| {
                if (item.movie_id == m.id) {
                    if (item.duration > 0) {
                        progress_pct = (item.position / item.duration) * 100.0;
                    }
                    break;
                }
            }

            const cast_terms = if (cast_names_map) |*map| map.get(m.id) else null;
            var poster_buf: [48]u8 = undefined;
            const resolved_poster = utils.resolveArtworkPath(&poster_buf, m.poster_path, m.has_thumb, 'm', m.id);
            try cards.appendMovieCard(&cards_buf, allocator, m.id, m.file_path, m.clean_name, m.title, resolved_poster, m.tmdb_id, progress_pct, is_admin, cast_terms, prio);
        }
    }

    const safe_lib_name = try utils.escapeHtmlAlloc(allocator, lib.name);
    defer allocator.free(safe_lib_name);

    return try template_engine.render(allocator, @embedFile("../templates/library_view.html"), .{
        .STYLE_CSS_URL = static_handler.style_css_url,
        .LIBRARY_NAME = safe_lib_name,
        .LIBRARY_STATS = stats_str,
        .SEARCH_PLACEHOLDER = search_placeholder,
        .NO_RESULTS_TEXT = no_results_text,
        .MOVIE_CARDS = cards_buf.items,
        .RESCAN_BTN = rescan_btn_html,
        .RENAME_BTN = rename_btn_html,
        .DELETE_BTN = delete_btn_html,
        .CSRF_TOKEN = csrf_token,
        .APP_VERSION = build_options.version,
    });
}
