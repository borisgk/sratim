const std = @import("std");
const db_mod = @import("../../db/db.zig");
const logging_mod = @import("../../db/logging.zig");
const template_engine = @import("../../core/template.zig");
const utils = @import("../utils.zig");
const cards = @import("cards.zig");
const build_options = @import("build_options");

const static_handler = @import("../handlers/static.zig");
const show_view_template: []const u8 = @embedFile("../templates/show_view.html");

pub fn renderCastCard(
    writer: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    person_id: i64,
    name: []const u8,
    character: ?[]const u8,
    profile_path: ?[]const u8,
    is_admin: bool,
) !void {
    try writer.appendSlice(allocator, "        <a href=\"/person?id=");
    var id_buf: [24]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d}", .{person_id});
    try writer.appendSlice(allocator, id_str);
    try writer.appendSlice(allocator, "\" class=\"cast-card\" data-name=\"");
    try utils.escapeHtml(writer, allocator, name);
    try writer.appendSlice(allocator, "\" data-character=\"");
    if (character) |ch| {
        try utils.escapeHtml(writer, allocator, ch);
    }
    try writer.appendSlice(allocator, "\">\n            <div class=\"cast-avatar-wrapper\">\n");

    if (profile_path) |p| {
        const safe_p_js = try utils.escapeJsAttrAlloc(allocator, p);
        defer allocator.free(safe_p_js);
        try writer.appendSlice(allocator, "                <img class=\"cast-avatar\" src=\"/images/profiles/w185");
        try utils.escapeHtml(writer, allocator, p);
        try writer.appendSlice(allocator, "\" alt=\"");
        try utils.escapeHtml(writer, allocator, name);
        try writer.appendSlice(allocator, "\" loading=\"lazy\" onerror=\"if(!this.dataset.triedTmdb){this.dataset.triedTmdb='1';this.src='https://image.tmdb.org/t/p/w185");
        try writer.appendSlice(allocator, safe_p_js);
        if (is_admin) {
            try writer.appendSlice(allocator, "';fetch('/api/images/cache?path='+encodeURIComponent('");
            try writer.appendSlice(allocator, safe_p_js);
            try writer.appendSlice(allocator, "'),{method:'POST',headers:{'X-CSRF-Token':document.querySelector('meta[name=csrf-token]')?.content||''}}).catch(()=>{});}else{this.style.display='none';this.nextElementSibling.style.display='flex';}\">\n");
        } else {
            try writer.appendSlice(allocator, "';}else{this.style.display='none';this.nextElementSibling.style.display='flex';}\">\n");
        }
        try writer.appendSlice(allocator, "                <div class=\"cast-avatar-placeholder\" style=\"display:none;\">\n");
        try writer.appendSlice(allocator, "                    <svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" width=\"40\" height=\"40\">\n");
        try writer.appendSlice(allocator, "                        <path d=\"M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2\"></path>\n");
        try writer.appendSlice(allocator, "                        <circle cx=\"12\" cy=\"7\" r=\"4\"></circle>\n");
        try writer.appendSlice(allocator, "                    </svg>\n                </div>\n");
    } else {
        try writer.appendSlice(allocator, "                <div class=\"cast-avatar-placeholder\">\n");
        try writer.appendSlice(allocator, "                    <svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" width=\"40\" height=\"40\">\n");
        try writer.appendSlice(allocator, "                        <path d=\"M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2\"></path>\n");
        try writer.appendSlice(allocator, "                        <circle cx=\"12\" cy=\"7\" r=\"4\"></circle>\n");
        try writer.appendSlice(allocator, "                    </svg>\n                </div>\n");
    }

    try writer.appendSlice(allocator, "            </div>\n            <div class=\"cast-name\">");
    try utils.escapeHtml(writer, allocator, name);
    try writer.appendSlice(allocator, "</div>\n            <div class=\"cast-character\">");
    if (character) |ch| {
        try utils.escapeHtml(writer, allocator, ch);
    }
    try writer.appendSlice(allocator, "</div>\n        </a>\n");
}

pub fn renderShowPage(
    allocator: std.mem.Allocator,
    show: db_mod.schema.Show,
    credits: []const db_mod.schema.ShowCredit,
    episodes: []const db_mod.schema.Episode,
    episode_progress: []const logging_mod.EpisodeProgressInfo,
    lib_opt: ?db_mod.schema.Library,
    cat: anytype,
    is_admin: bool,
    csrf_token: []const u8,
    requested_season: ?i32,
) ![]u8 {
    var progress_map = std.AutoHashMap(i64, logging_mod.EpisodeProgressInfo).init(allocator);
    defer progress_map.deinit();
    if (episode_progress.len > 0) {
        try progress_map.ensureTotalCapacity(@intCast(episode_progress.len));
        for (episode_progress) |p| {
            progress_map.putAssumeCapacity(p.episode_id, p);
        }
    }
    var cast_count: usize = 0;
    for (credits) |c| {
        if (c.is_cast) cast_count += 1;
    }
    const has_cast = cast_count > 0;

    var seasons_list = std.ArrayList(i32).empty;
    defer seasons_list.deinit(allocator);
    var episode_count: usize = 0;

    for (episodes) |ep| {
        if (!ep.is_present) continue;
        episode_count += 1;
        const s = @as(i32, @intCast(ep.season));
        if (seasons_list.items.len == 0 or seasons_list.items[seasons_list.items.len - 1] != s) {
            try seasons_list.append(allocator, s);
        }
    }

    var stats_buf: [128]u8 = undefined;
    const show_stats = if (seasons_list.items.len > 0)
        try std.fmt.bufPrint(&stats_buf, "{d} {s} · {d} {s}", .{
            seasons_list.items.len,
            if (seasons_list.items.len == 1) "season" else "seasons",
            episode_count,
            if (episode_count == 1) "episode" else "episodes",
        })
    else
        try std.fmt.bufPrint(&stats_buf, "{d} {s}", .{
            episode_count,
            if (episode_count == 1) "episode" else "episodes",
        });

    const has_multiple_seasons = seasons_list.items.len > 1;

    // Default active season: honor valid requested_season, else prefer Season 1, else first season in list
    var default_season: i32 = -1;
    if (seasons_list.items.len > 0) {
        var found_requested = false;
        if (requested_season) |req_s| {
            for (seasons_list.items) |s| {
                if (s == req_s) {
                    default_season = req_s;
                    found_requested = true;
                    break;
                }
            }
        }
        if (!found_requested) {
            default_season = seasons_list.items[0];
            for (seasons_list.items) |s| {
                if (s == 1) {
                    default_season = 1;
                    break;
                }
            }
        }
    }

    // Generate Season Tabs HTML if multiple seasons or single season with cast
    const should_render_tabs = has_multiple_seasons or (seasons_list.items.len >= 1 and has_cast) or (seasons_list.items.len == 0 and has_cast);

    var tabs_buf = std.ArrayList(u8).empty;
    defer tabs_buf.deinit(allocator);

    if (should_render_tabs) {
        try tabs_buf.appendSlice(allocator, "<div class=\"season-tabs-container show-tabs-inline\">\n    <nav class=\"season-tabs\" role=\"tablist\" aria-label=\"Seasons\">\n");
        for (seasons_list.items) |s| {
            const is_active = (s == default_season);
            const active_class = if (is_active) " active" else "";
            const aria_selected = if (is_active) "true" else "false";

            var label_buf: [32]u8 = undefined;
            const label = if (s == 0) "Specials" else try std.fmt.bufPrint(&label_buf, "Season {d}", .{s});

            const tab_btn = try std.fmt.allocPrint(allocator,
                \\        <button type="button" role="tab" class="season-tab{s}" data-season="{d}" aria-selected="{s}" aria-controls="season-{d}">{s}</button>
                \\
            , .{ active_class, s, aria_selected, s, label });
            defer allocator.free(tab_btn);
            try tabs_buf.appendSlice(allocator, tab_btn);
        }

        if (has_cast) {
            const cast_is_active = (default_season == -1);
            const cast_active_class = if (cast_is_active) " active" else "";
            const cast_aria_selected = if (cast_is_active) "true" else "false";
            const cast_tab_btn = try std.fmt.allocPrint(allocator,
                \\        <button type="button" role="tab" class="season-tab{s}" data-season="cast" aria-selected="{s}" aria-controls="season-cast">Cast</button>
                \\
            , .{ cast_active_class, cast_aria_selected });
            defer allocator.free(cast_tab_btn);
            try tabs_buf.appendSlice(allocator, cast_tab_btn);
        }

        try tabs_buf.appendSlice(allocator, "    </nav>\n</div>\n");
    }

    var seasons_buf = std.ArrayList(u8).empty;
    defer seasons_buf.deinit(allocator);

    var current_season: ?i32 = null;
    var active_ep_idx: usize = 0;

    for (episodes) |ep| {
        if (!ep.is_present) continue;
        const ep_id = ep.id;
        const file_path = ep.file_path;
        const season = @as(i32, @intCast(ep.season));
        const episode = @as(i32, @intCast(ep.episode));

        if (current_season == null or season != current_season.?) {
            if (current_season != null) {
                try seasons_buf.appendSlice(allocator, "    </div>\n</section>\n");
            }
            current_season = season;

            const is_active = (!should_render_tabs and !has_cast) or (season == default_season);
            const active_class = if (is_active) " active" else "";
            const hide_style = if (is_active) "" else " style=\"display: none;\"";

            var label_buf: [32]u8 = undefined;
            const label = if (season == 0) "Specials" else try std.fmt.bufPrint(&label_buf, "Season {d}", .{season});

            const section_header = try std.fmt.allocPrint(allocator,
                \\<section class="season-section{s}" id="season-{d}" data-season="{d}"{s}>
                \\    <h2 class="hub-section-title season-heading">{s}</h2>
                \\    <div class="episode-list">
                \\
            , .{ active_class, season, season, hide_style, label });
            defer allocator.free(section_header);
            try seasons_buf.appendSlice(allocator, section_header);
        }

        const ep_title_opt = ep.title;
        const ep_overview_opt = ep.overview;
        var ep_still_buf: [48]u8 = undefined;
        const ep_still_path_opt = utils.resolveArtworkPath(&ep_still_buf, ep.still_path, ep.has_thumb, 'e', ep.id);
        const basename = std.fs.path.basename(file_path);

        var buf: [16]u8 = undefined;
        const ep_num = try std.fmt.bufPrint(&buf, "Episode {d}", .{episode});

        const display_title = if (ep_title_opt) |t| t else basename;
        const display_overview = if (ep_overview_opt) |o| o else "No description available.";

        const prog_opt = progress_map.get(ep.id);
        const saved_pos: f64 = if (prog_opt) |p| p.position else 0.0;
        const eff_dur: f64 = if (prog_opt) |p| (if (p.duration > 0.0) p.duration else ep.duration_sec) else ep.duration_sec;
        const watch_state = utils.classifyWatchState(saved_pos, eff_dur);

        var ep_row_prefix_buf: [96]u8 = undefined;
        const ep_row_prefix = try std.fmt.bufPrint(&ep_row_prefix_buf, "    <div class=\"episode-row\" id=\"episode-{d}\" data-episode-id=\"{d}\" data-name=\"", .{ ep_id, ep_id });
        try seasons_buf.appendSlice(allocator, ep_row_prefix);
        try utils.escapeHtml(&seasons_buf, allocator, display_title);
        try seasons_buf.appendSlice(allocator, "\">\n");

        if (ep_still_path_opt != null and ep_still_path_opt.?.len > 0) {
            try seasons_buf.appendSlice(allocator, "        <div class=\"episode-card has-poster\">\n");
        } else {
            try seasons_buf.appendSlice(allocator, "        <div class=\"episode-card\">\n");
        }

        if (ep_still_path_opt != null and ep_still_path_opt.?.len > 0) {
            const ep_prio: cards.ImagePriority = if (season == default_season) blk: {
                const p: cards.ImagePriority = if (active_ep_idx == 0) .high else if (active_ep_idx < 3) .eager else .lazy;
                active_ep_idx += 1;
                break :blk p;
            } else .lazy;
            try seasons_buf.appendSlice(allocator, "            <img class=\"poster-img\" width=\"300\" height=\"169\" ");
            try cards.appendImgLoadingAttrs(&seasons_buf, allocator, ep_prio);
            try seasons_buf.appendSlice(allocator, " alt=\"\" src=\"");
            try utils.appendArtworkSrc(&seasons_buf, allocator, "/images/stills/w300", ep_still_path_opt.?);
            try seasons_buf.appendSlice(allocator, "\">\n");
        }

        const safe_ep_label = try utils.escapeHtmlAlloc(allocator, display_title);
        defer allocator.free(safe_ep_label);
        const card_inner_top = try std.fmt.allocPrint(allocator,
            \\            <a href="/player?episode_id={d}" class="play-link" aria-label="{s}"></a>
            \\            <div class="card-content">
            \\                <div class="card-top">
            \\                    <div class="icon-wrapper">
            \\                        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="24" height="24">
            \\                            <path d="M15 10l5-3.07v10.14L15 14v-4z" stroke-linecap="round" stroke-linejoin="round"/>
            \\                            <rect x="4" y="6" width="11" height="12" rx="2" stroke-linecap="round" stroke-linejoin="round"/>
            \\                        </svg>
            \\                    </div>
            \\                </div>
            \\            </div>
            \\
        , .{ ep_id, safe_ep_label });
        defer allocator.free(card_inner_top);
        try seasons_buf.appendSlice(allocator, card_inner_top);

        if (watch_state == .in_progress and eff_dur > 0.0) {
            const pct = std.math.clamp((saved_pos / eff_dur) * 100.0, 1.0, 95.0);
            var pct_buf: [32]u8 = undefined;
            const pct_str = std.fmt.bufPrint(&pct_buf, "{d:.1}", .{pct}) catch "1.0";
            try seasons_buf.appendSlice(allocator, "            <div class=\"card-progress\"><div class=\"progress-fill\" style=\"width: ");
            try seasons_buf.appendSlice(allocator, pct_str);
            try seasons_buf.appendSlice(allocator, "%;\"></div></div>\n");
        }

        try seasons_buf.appendSlice(allocator, "        </div>\n        <div class=\"episode-info\">\n            <div class=\"episode-title-row\">\n                <h3 class=\"episode-title\" title=\"");
        try utils.escapeHtml(&seasons_buf, allocator, display_title);
        try seasons_buf.appendSlice(allocator, "\">");
        try seasons_buf.appendSlice(allocator, ep_num);
        try seasons_buf.appendSlice(allocator, " - ");
        try utils.escapeHtml(&seasons_buf, allocator, display_title);
        try seasons_buf.appendSlice(allocator, "</h3>\n");

        if (watch_state == .watched) {
            try seasons_buf.appendSlice(allocator,
                \\                <span class="episode-watched-badge" title="Watched"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" width="12" height="12"><polyline points="20 6 9 17 4 12"></polyline></svg>Watched</span>
                \\
            );
        }

        try seasons_buf.appendSlice(allocator, "            </div>\n            <p class=\"episode-overview\">");
        try utils.escapeHtml(&seasons_buf, allocator, display_overview);
        try seasons_buf.appendSlice(allocator, "</p>\n");

        if (watch_state == .in_progress) {
            var ts_buf: [24]u8 = undefined;
            const ts_str = utils.formatTimestamp(&ts_buf, saved_pos);
            const actions_html = try std.fmt.allocPrint(allocator,
                \\            <div class="episode-actions">
                \\                <a href="/player?episode_id={d}" class="episode-action-btn episode-resume-btn">
                \\                    <svg viewBox="0 0 24 24" fill="currentColor" width="14" height="14"><path d="M8 5v14l11-7z"/></svg>
                \\                    Resume {s}
                \\                </a>
                \\                <a href="/player?episode_id={d}&amp;start=0" class="episode-action-btn episode-restart-btn">
                \\                    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" width="14" height="14"><path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/></svg>
                \\                    Play from start
                \\                </a>
                \\            </div>
                \\
            , .{ ep_id, ts_str, ep_id });
            defer allocator.free(actions_html);
            try seasons_buf.appendSlice(allocator, actions_html);
        }

        try seasons_buf.appendSlice(allocator, "        </div>\n    </div>\n");
    }

    if (current_season != null) {
        try seasons_buf.appendSlice(allocator, "    </div>\n</section>\n");
    } else {
        try seasons_buf.appendSlice(allocator, "<p class=\"no-episodes-msg\">No episodes found.</p>\n");
    }

    // Generate Cast HTML
    var cast_buf = std.ArrayList(u8).empty;
    defer cast_buf.deinit(allocator);

    if (has_cast) {
        const cast_is_active = (default_season == -1);
        const cast_active_class = if (cast_is_active) " active" else "";
        const cast_hide_style = if (cast_is_active) "" else " style=\"display: none;\"";

        const cast_header = try std.fmt.allocPrint(allocator,
            \\<section class="season-section show-cast-section{s}" id="season-cast" data-season="cast"{s}>
            \\    <h2 class="hub-section-title season-heading">Cast</h2>
            \\
        , .{ cast_active_class, cast_hide_style });
        defer allocator.free(cast_header);
        try cast_buf.appendSlice(allocator, cast_header);

        // Check for creators and directors
        var creator_count: usize = 0;
        var creators_buf = std.ArrayList(u8).empty;
        defer creators_buf.deinit(allocator);

        var seen_creators = std.AutoHashMap(i64, void).init(allocator);
        defer seen_creators.deinit();

        for (credits) |c| {
            if (!c.is_cast and c.job != null and (std.mem.eql(u8, c.job.?, "Creator") or std.mem.eql(u8, c.job.?, "Created by"))) {
                if (seen_creators.contains(c.person_id)) continue;
                try seen_creators.put(c.person_id, {});

                if (creator_count > 0) {
                    try creators_buf.appendSlice(allocator, ", ");
                }
                const safe_creator = try utils.escapeHtmlAlloc(allocator, c.name);
                defer allocator.free(safe_creator);
                const link = try std.fmt.allocPrint(allocator, "<a href=\"/person?id={d}\" class=\"show-creator-link\">{s}</a>", .{ c.person_id, safe_creator });
                defer allocator.free(link);
                try creators_buf.appendSlice(allocator, link);
                creator_count += 1;
            }
        }

        if (creator_count > 0) {
            try cast_buf.appendSlice(allocator, "    <p class=\"show-creators\"><span class=\"show-creators-label\">Created by</span> ");
            try cast_buf.appendSlice(allocator, creators_buf.items);
            try cast_buf.appendSlice(allocator, "</p>\n");
        }

        var director_count: usize = 0;
        var directors_buf = std.ArrayList(u8).empty;
        defer directors_buf.deinit(allocator);

        var seen_directors = std.AutoHashMap(i64, void).init(allocator);
        defer seen_directors.deinit();

        for (credits) |c| {
            if (!c.is_cast and c.job != null and (std.mem.eql(u8, c.job.?, "Director") or std.mem.eql(u8, c.job.?, "Series Director"))) {
                if (seen_directors.contains(c.person_id)) continue;
                try seen_directors.put(c.person_id, {});

                if (director_count > 0) {
                    try directors_buf.appendSlice(allocator, ", ");
                }
                const safe_director = try utils.escapeHtmlAlloc(allocator, c.name);
                defer allocator.free(safe_director);
                const link = try std.fmt.allocPrint(allocator, "<a href=\"/person?id={d}\" class=\"show-creator-link\">{s}</a>", .{ c.person_id, safe_director });
                defer allocator.free(link);
                try directors_buf.appendSlice(allocator, link);
                director_count += 1;
            }
        }

        if (director_count > 0) {
            try cast_buf.appendSlice(allocator, "    <p class=\"show-creators\"><span class=\"show-creators-label\">Directed by</span> ");
            try cast_buf.appendSlice(allocator, directors_buf.items);
            try cast_buf.appendSlice(allocator, "</p>\n");
        }

        try cast_buf.appendSlice(allocator, "    <div class=\"cast-grid details-cast-grid\">\n");

        for (credits) |c| {
            if (!c.is_cast) continue;

            var person_opt: ?db_mod.schema.Person = null;
            defer if (person_opt) |*p| p.deinit(allocator);

            var profile_path = c.profile_path;
            if (profile_path == null) {
                if (cat.getPersonById(allocator, c.person_id) catch null) |p| {
                    person_opt = p;
                    profile_path = person_opt.?.profile_path;
                }
            }

            try renderCastCard(&cast_buf, allocator, c.person_id, c.name, c.character, profile_path, is_admin);
        }

        try cast_buf.appendSlice(allocator, "    </div>\n</section>\n");
    }

    var lib_id_buf: [32]u8 = undefined;
    const lib_id_str = try std.fmt.bufPrint(&lib_id_buf, "{d}", .{show.library_id});

    const lib_name = if (lib_opt) |l| l.name else "Library";

    var backdrop_html = std.ArrayList(u8).empty;
    defer backdrop_html.deinit(allocator);

    if (show.backdrop_path != null and show.backdrop_path.?.len > 0) {
        try backdrop_html.appendSlice(allocator, "<div class=\"details-backdrop\" style=\"background-image: url('/images/backdrops/original");
        try utils.escapeHtml(&backdrop_html, allocator, show.backdrop_path.?);
        try backdrop_html.appendSlice(allocator, "');\"><div class=\"details-overlay\"></div></div>");
    }

    var poster_html = std.ArrayList(u8).empty;
    defer poster_html.deinit(allocator);
    var poster_buf: [48]u8 = undefined;
    if (utils.resolveArtworkPath(&poster_buf, show.poster_path, show.has_thumb, 's', show.id)) |resolved_poster| {
        try poster_html.appendSlice(allocator, "<div class=\"details-poster-wrapper show-poster-wrapper\"><div class=\"details-poster\" style=\"background-image: url('/images/posters/original");
        try utils.escapeHtml(&poster_html, allocator, resolved_poster);
        try poster_html.appendSlice(allocator, "');\"></div></div>");
    }

    var overview_html = std.ArrayList(u8).empty;
    defer overview_html.deinit(allocator);
    if (show.overview) |ov| {
        if (ov.len > 0) {
            try overview_html.appendSlice(allocator, "<p class=\"details-overview\">");
            try utils.escapeHtml(&overview_html, allocator, ov);
            try overview_html.appendSlice(allocator, "</p>");
        }
    }

    var admin_actions_html = std.ArrayList(u8).empty;
    defer admin_actions_html.deinit(allocator);

    var show_id_buf: [32]u8 = undefined;
    const show_id_str = try std.fmt.bufPrint(&show_id_buf, "{d}", .{show.id});

    if (is_admin) {
        try admin_actions_html.appendSlice(allocator,
            \\<button id="refetch-cast-btn" class="lib-nav-pill rescan" data-id="
        );
        try admin_actions_html.appendSlice(allocator, show_id_str);
        try admin_actions_html.appendSlice(allocator,
            \\">
            \\    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="16" height="16">
            \\        <polyline points="23 4 23 10 17 10"></polyline>
            \\        <polyline points="1 20 1 14 7 14"></polyline>
            \\        <path d="M3.51 9a9 9 0 0 1 14.85-3.36L23 10M1 14l4.64 4.36A9 9 0 0 0 20.49 15"></path>
            \\    </svg>
            \\    <span>Refetch Cast</span>
            \\</button>
        );
    }

    const safe_show_title = try utils.escapeHtmlAlloc(allocator, show.title);
    defer allocator.free(safe_show_title);
    const safe_lib_name = try utils.escapeHtmlAlloc(allocator, lib_name);
    defer allocator.free(safe_lib_name);

    return try template_engine.render(allocator, show_view_template, .{
        .STYLE_CSS_URL = static_handler.style_css_url,
        .SHOW_TITLE = safe_show_title,
        .SHOW_STATS = show_stats,
        .SHOW_POSTER_HTML = poster_html.items,
        .SHOW_OVERVIEW_HTML = overview_html.items,
        .LIBRARY_ID = lib_id_str,
        .LIBRARY_NAME = safe_lib_name,
        .SEASON_TABS_HTML = tabs_buf.items,
        .SEASONS_HTML = seasons_buf.items,
        .CAST_HTML = cast_buf.items,
        .SHOW_BACKDROP_HTML = backdrop_html.items,
        .ADMIN_ACTIONS_HTML = admin_actions_html.items,
        .CSRF_TOKEN = csrf_token,
        .APP_VERSION = build_options.version,
    });
}
