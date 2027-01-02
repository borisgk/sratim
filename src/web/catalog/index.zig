const std = @import("std");
const template_engine = @import("../../core/template.zig");
const db_mod = @import("../../db/db.zig");
const library_mod = @import("../../db/library.zig");
const logging_mod = @import("../../db/logging.zig");
const cards = @import("cards.zig");
const utils = @import("../utils.zig");
const build_options = @import("build_options");

const static_handler = @import("../handlers/static.zig");

/// Generates the HTML catalog of libraries along with recently watched shelf.
pub fn generateHtml(
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    username: []const u8,
    is_admin: bool,
    csrf_token: []const u8,
) ![]u8 {
    const libraries = try library_mod.getLibraries(database, allocator);
    defer {
        for (libraries) |lib| {
            allocator.free(lib.name);
            allocator.free(lib.path);
            allocator.free(lib.metadata_language);
            if (lib.ignore_patterns) |pat| allocator.free(pat);
        }
        allocator.free(libraries);
    }

    var cards_buf = std.ArrayList(u8).empty;
    defer cards_buf.deinit(allocator);

    var sidebar_libs_buf = std.ArrayList(u8).empty;
    defer sidebar_libs_buf.deinit(allocator);

    const cat = database.catalog orelse return "";

    var lib_stats_map = try cat.getLibraryStatsMap(allocator);
    defer lib_stats_map.deinit();

    if (libraries.len == 0) {
        try cards_buf.appendSlice(allocator,
            \\            <div class="empty-state">
            \\                <h3>No Libraries Configured</h3>
            \\                <p>Get started by adding a media folder using the "Add Library" button in the sidebar.</p>
            \\            </div>
        );
    } else {
        for (libraries) |lib| {
            const bg_image = switch (lib.lib_type) {
                .Movies => "/assets/movies.webp",
                .Shows => "/assets/shows.webp",
                .Other => "/assets/other.webp",
            };

            const card_start = try std.fmt.allocPrint(allocator, "            <a href=\"/library?id={d}\" class=\"library-card\" data-name=\"", .{lib.id});
            defer allocator.free(card_start);
            try cards_buf.appendSlice(allocator, card_start);
            try utils.escapeHtml(&cards_buf, allocator, lib.name);
            const card_bg = try std.fmt.allocPrint(allocator, "\" style=\"background-image: linear-gradient(to top, rgba(0,0,0,0.95) 0%, rgba(0,0,0,0.4) 50%, rgba(0,0,0,0.1) 100%), url('{s}');\">\n", .{bg_image});
            defer allocator.free(card_bg);
            try cards_buf.appendSlice(allocator, card_bg);

            try cards_buf.appendSlice(allocator, "                <div class=\"card-top\">\n                    <div class=\"card-info\">\n                        <h3 class=\"library-title\">");
            try utils.escapeHtml(&cards_buf, allocator, lib.name);
            try cards_buf.appendSlice(allocator, "</h3>\n                    </div>\n                </div>\n                <div class=\"card-bottom\">\n                    <span class=\"type-badge\">");
            try cards_buf.appendSlice(allocator, lib.lib_type.toString());
            try cards_buf.appendSlice(allocator, "</span>\n                </div>\n            </a>\n");

            // Sidebar library navigation link
            const icon_class = switch (lib.lib_type) {
                .Movies => "movies",
                .Shows => "shows",
                .Other => "other",
            };
            const icon_svg = switch (lib.lib_type) {
                .Movies => "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" width=\"18\" height=\"18\"><rect x=\"2\" y=\"2\" width=\"20\" height=\"20\" rx=\"2.18\" ry=\"2.18\"/><line x1=\"7\" y1=\"2\" x2=\"7\" y2=\"22\"/><line x1=\"17\" y1=\"2\" x2=\"17\" y2=\"22\"/><line x1=\"2\" y1=\"12\" x2=\"22\" y2=\"12\"/><line x1=\"2\" y1=\"7\" x2=\"7\" y2=\"7\"/><line x1=\"2\" y1=\"17\" x2=\"7\" y2=\"17\"/><line x1=\"17\" y1=\"17\" x2=\"22\" y2=\"17\"/><line x1=\"17\" y1=\"7\" x2=\"22\" y2=\"7\"/></svg>",
                .Shows => "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" width=\"18\" height=\"18\"><rect x=\"2\" y=\"7\" width=\"20\" height=\"15\" rx=\"2\" ry=\"2\"/><polyline points=\"17 2 12 7 7 2\"/></svg>",
                .Other => "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" width=\"18\" height=\"18\"><path d=\"M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z\"/></svg>",
            };
            const nav_start = try std.fmt.allocPrint(allocator, "                        <a href=\"/library?id={d}\" class=\"hub-nav-item lib-item\">\n                            <span class=\"hub-nav-icon {s}\">{s}</span>\n                            <span class=\"hub-nav-item-col\">\n                                <span class=\"hub-nav-item-text\">", .{ lib.id, icon_class, icon_svg });
            defer allocator.free(nav_start);
            try sidebar_libs_buf.appendSlice(allocator, nav_start);
            try utils.escapeHtml(&sidebar_libs_buf, allocator, lib.name);
            try sidebar_libs_buf.appendSlice(allocator, "</span>\n                                <span class=\"hub-nav-stats\">");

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
            try sidebar_libs_buf.appendSlice(allocator, stats_str);
            try sidebar_libs_buf.appendSlice(allocator, "</span>\n                            </span>\n                        </a>\n");
        }
    }

    // Generate Continue Watching section for movies and episodes
    var recently_watched_section_buf = std.ArrayList(u8).empty;
    defer recently_watched_section_buf.deinit(allocator);

    const recent_items = logging_mod.getRecentlyWatched(database, allocator, username, 20) catch &[_]logging_mod.RecentlyWatchedItem{};
    defer allocator.free(recent_items);

    var recent_cards_buf = std.ArrayList(u8).empty;
    defer recent_cards_buf.deinit(allocator);

    var recent_count: usize = 0;

    for (recent_items) |item| {
        if (item.media_type == .movie) {
            if (cat.getMovieById(allocator, item.item_id) catch null) |mov| {
                defer {
                    var mut = mov;
                    mut.deinit(allocator);
                }
                if (mov.is_present) {
                    var progress_pct: ?f64 = null;
                    if (item.duration > 0) {
                        progress_pct = (item.position / item.duration) * 100.0;
                    }

                    recent_count += 1;
                    const prio: cards.ImagePriority = if (recent_count == 1) .high else if (recent_count <= 6) .eager else .lazy;
                    var poster_buf: [48]u8 = undefined;
                    const resolved_poster = utils.resolveArtworkPath(&poster_buf, mov.poster_path, mov.has_thumb, 'm', mov.id);
                    try cards.appendMovieCard(&recent_cards_buf, allocator, item.item_id, null, mov.clean_name, mov.title, resolved_poster, null, progress_pct, false, null, prio);
                }
            }
        } else if (item.media_type == .episode) {
            if (cat.getEpisodeById(allocator, item.item_id) catch null) |ep| {
                defer {
                    var mut = ep;
                    mut.deinit(allocator);
                }
                if (ep.is_present) {
                    if (cat.getShowById(allocator, ep.show_id) catch null) |sh| {
                        defer {
                            var mut_sh = sh;
                            mut_sh.deinit(allocator);
                        }
                        if (sh.is_present) {
                            const basename = std.fs.path.basename(ep.file_path);
                            const ep_display_name = ep.title orelse basename;

                            var ep_badge_buf: [32]u8 = undefined;
                            const ep_badge = std.fmt.bufPrint(&ep_badge_buf, "S{d}:E{d}", .{ ep.season, ep.episode }) catch "TV";

                            var progress_pct: ?f64 = null;
                            if (item.duration > 0) {
                                progress_pct = (item.position / item.duration) * 100.0;
                            }

                            recent_count += 1;
                            const prio: cards.ImagePriority = if (recent_count == 1) .high else if (recent_count <= 6) .eager else .lazy;
                            var artwork_buf: [48]u8 = undefined;
                            const ep_artwork = utils.resolveArtworkPath(&artwork_buf, ep.still_path, ep.has_thumb, 'e', ep.id);
                            const resolved_artwork = ep_artwork orelse utils.resolveArtworkPath(&artwork_buf, sh.poster_path, sh.has_thumb, 's', sh.id);
                            const tmdb_prefix: []const u8 = if (ep_artwork != null) "/images/stills/w300" else "/images/posters/w185";
                            try cards.appendEpisodeRecentCard(&recent_cards_buf, allocator, item.item_id, sh.title, ep_display_name, resolved_artwork, tmdb_prefix, ep_badge, progress_pct, prio);
                        }
                    }
                }
            }
        }
    }

    if (recent_count > 0) {
        try recently_watched_section_buf.appendSlice(allocator,
            \\<section id="recently-watched-section" class="hub-section">
            \\    <div class="hub-section-header">
            \\        <div>
            \\            <h2 class="hub-section-title">Continue Watching</h2>
            \\            <p class="hub-section-subtitle">Pick up right where you left off across movies and episodes.</p>
            \\        </div>
            \\        <div class="hub-carousel-controls" data-carousel-controls="continue-watching-row">
            \\            <button type="button" class="hub-carousel-btn" data-dir="-1" aria-label="Scroll Continue Watching left">
            \\                <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" width="18" height="18"><polyline points="15 18 9 12 15 6"/></svg>
            \\            </button>
            \\            <button type="button" class="hub-carousel-btn" data-dir="1" aria-label="Scroll Continue Watching right">
            \\                <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" width="18" height="18"><polyline points="9 18 15 12 9 6"/></svg>
            \\            </button>
            \\        </div>
            \\    </div>
            \\    <div class="hub-carousel-row" id="continue-watching-row">
        );
        try recently_watched_section_buf.appendSlice(allocator, recent_cards_buf.items);
        try recently_watched_section_buf.appendSlice(allocator,
            \\    </div>
            \\</section>
        );
    }

    // Generate Recently Added section (Movies + smartly-grouped TV Shows)
    var recently_added_section_buf = std.ArrayList(u8).empty;
    defer recently_added_section_buf.deinit(allocator);

    const recently_added = cat.getRecentlyAdded(allocator, 20) catch &.{};
    defer {
        for (recently_added) |*ra| {
            var mut = ra.*;
            mut.deinit(allocator);
        }
        if (recently_added.len > 0) allocator.free(recently_added);
    }

    if (recently_added.len > 0) {
        try recently_added_section_buf.appendSlice(allocator,
            \\<section id="recently-added-section" class="hub-section">
            \\    <div class="hub-section-header">
            \\        <div>
            \\            <h2 class="hub-section-title">Recently Added</h2>
            \\            <p class="hub-section-subtitle">Latest movies, episodes, and seasons added to your libraries.</p>
            \\        </div>
            \\        <div class="hub-carousel-controls" data-carousel-controls="recently-added-row">
            \\            <button type="button" class="hub-carousel-btn" data-dir="-1" aria-label="Scroll Recently Added left">
            \\                <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" width="18" height="18"><polyline points="15 18 9 12 15 6"/></svg>
            \\            </button>
            \\            <button type="button" class="hub-carousel-btn" data-dir="1" aria-label="Scroll Recently Added right">
            \\                <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" width="18" height="18"><polyline points="9 18 15 12 9 6"/></svg>
            \\            </button>
            \\        </div>
            \\    </div>
            \\    <div class="hub-carousel-row" id="recently-added-row">
        );
        for (recently_added, 0..) |ra, ra_idx| {
            const prio: cards.ImagePriority = if (recent_count == 0 and ra_idx == 0) .high else if (ra_idx < 6) .eager else .lazy;
            const href_prefix = if (ra.kind == .movie) "/details?id=" else "/show?id=";
            var poster_buf: [48]u8 = undefined;
            const thumb_prefix: u8 = if (ra.kind == .movie) 'm' else 's';
            const resolved_poster = utils.resolveArtworkPath(&poster_buf, ra.poster_path, ra.has_thumb, thumb_prefix, ra.id);
            const has_poster = resolved_poster != null;
            try recently_added_section_buf.appendSlice(allocator, "        <div class=\"movie-item\">\n            <div class=\"movie-card");
            if (has_poster) try recently_added_section_buf.appendSlice(allocator, " has-poster");
            try recently_added_section_buf.appendSlice(allocator, "\" data-name=\"");
            try utils.escapeHtml(&recently_added_section_buf, allocator, ra.title);
            try recently_added_section_buf.appendSlice(allocator, "\">\n");
            if (resolved_poster) |rp| {
                try recently_added_section_buf.appendSlice(allocator, "                <img class=\"poster-img\" width=\"185\" height=\"278\" ");
                try cards.appendImgLoadingAttrs(&recently_added_section_buf, allocator, prio);
                try recently_added_section_buf.appendSlice(allocator, " alt=\"\" src=\"");
                try utils.appendArtworkSrc(&recently_added_section_buf, allocator, "/images/posters/w185", rp);
                try recently_added_section_buf.appendSlice(allocator, "\">\n");
            }
            const link_str = try std.fmt.allocPrint(allocator, "                <a href=\"{s}{d}\" class=\"play-link\" aria-label=\"", .{ href_prefix, ra.id });
            defer allocator.free(link_str);
            try recently_added_section_buf.appendSlice(allocator, link_str);
            try utils.escapeHtml(&recently_added_section_buf, allocator, ra.title);
            try recently_added_section_buf.appendSlice(allocator, "\"></a>\n");
            try recently_added_section_buf.appendSlice(allocator, "                <div class=\"card-content\">\n                    <div class=\"card-top\">\n                        <div class=\"icon-wrapper\">\n                            <svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" width=\"24\" height=\"24\"><rect x=\"2\" y=\"2\" width=\"20\" height=\"20\" rx=\"2.18\" ry=\"2.18\"/><line x1=\"7\" y1=\"2\" x2=\"7\" y2=\"22\"/><line x1=\"17\" y1=\"2\" x2=\"17\" y2=\"22\"/><line x1=\"2\" y1=\"12\" x2=\"22\" y2=\"12\"/></svg>\n                        </div>\n                    </div>\n");
            if (ra.badge.len > 0) {
                try recently_added_section_buf.appendSlice(allocator, "                    <div class=\"card-bottom\">\n                        <span class=\"type-badge\">");
                try utils.escapeHtml(&recently_added_section_buf, allocator, ra.badge);
                try recently_added_section_buf.appendSlice(allocator, "</span>\n                    </div>\n");
            }
            try recently_added_section_buf.appendSlice(allocator, "                </div>\n            </div>\n            <h3 class=\"movie-title\">");
            try utils.escapeHtml(&recently_added_section_buf, allocator, ra.title);
            try recently_added_section_buf.appendSlice(allocator, "</h3>\n        </div>\n");
        }
        try recently_added_section_buf.appendSlice(allocator,
            \\    </div>
            \\</section>
        );
    }

    const admin_link_html = if (is_admin)
        \\<a href="/admin" class="hub-nav-item admin-link">
        \\    <span class="hub-nav-item-main">
        \\        <span class="hub-nav-icon admin">
        \\            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="18" height="18">
        \\                <path d="M12 15a3 3 0 100-6 3 3 0 000 6z"/>
        \\                <path d="M19.4 15a1.65 1.65 0 00.33 1.82l.06.06a2 2 0 010 2.83 2 2 0 01-2.83 0l-.06-.06a1.65 1.65 0 00-1.82-.33 1.65 1.65 0 00-1 1.51V21a2 2 0 01-2 2 2 2 0 01-2-2v-.09A1.65 1.65 0 009 19.4a1.65 1.65 0 00-1.82.33l-.06.06a2 2 0 01-2.83 0 2 2 0 010-2.83l.06-.06a1.65 1.65 0 00.33-1.82 1.65 1.65 0 00-1.51-1H3a2 2 0 01-2-2 2 2 0 012-2h.09A1.65 1.65 0 004.6 9a1.65 1.65 0 00-.33-1.82l-.06-.06a2 2 0 010-2.83 2 2 0 012.83 0l.06.06a1.65 1.65 0 001.82.33H9a1.65 1.65 0 001-1.51V3a2 2 0 012-2 2 2 0 012 2v.09a1.65 1.65 0 001 1.51 1.65 1.65 0 001.82-.33l.06-.06a2 2 0 012.83 0 2 2 0 010 2.83l-.06.06a1.65 1.65 0 00-.33 1.82V9a1.65 1.65 0 001.51 1H21a2 2 0 012 2 2 2 0 01-2 2h-.09a1.65 1.65 0 00-1.51 1z"/>
        \\            </svg>
        \\        </span>
        \\        <span class="hub-nav-item-text">Admin</span>
        \\    </span>
        \\</a>
    else
        "";

    return template_engine.render(allocator, @embedFile("../templates/catalog.html"), .{
        .STYLE_CSS_URL = static_handler.style_css_url,
        .LIBRARY_CARDS = cards_buf.items,
        .SIDEBAR_LIBRARIES = sidebar_libs_buf.items,
        .RECENTLY_WATCHED_SECTION = recently_watched_section_buf.items,
        .RECENTLY_ADDED_SECTION = recently_added_section_buf.items,
        .ADMIN_LINK = admin_link_html,
        .CSRF_TOKEN = csrf_token,
        .APP_VERSION = build_options.version,
    });
}
