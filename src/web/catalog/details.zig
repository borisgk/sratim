const std = @import("std");
const db_mod = @import("../../db/db.zig");
const library_mod = @import("../../db/library.zig");
const metadata_mod = @import("../../db/metadata.zig");
const logging_mod = @import("../../db/logging.zig");
const template_engine = @import("../../core/template.zig");
const utils = @import("../utils.zig");
const build_options = @import("build_options");

const static_handler = @import("../handlers/static.zig");

pub fn generateDetailsHtml(
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    movie_id: i64,
    username: []const u8,
    is_admin: bool,
    csrf_token: []const u8,
) ![]u8 {
    const template = @embedFile("../templates/details.html");
    const info_opt = try metadata_mod.getMovieInfoById(database, allocator, movie_id);
    if (info_opt == null) return error.MovieNotFound;
    const info = info_opt.?;
    defer allocator.free(info.file_path);

    const meta = try metadata_mod.getMetadataById(database, allocator, movie_id);
    defer if (meta) |m| {
        allocator.free(m.file_path);
        allocator.free(m.title);
        if (m.overview) |ov| allocator.free(ov);
        if (m.poster_path) |pp| allocator.free(pp);
        if (m.backdrop_path) |bp| allocator.free(bp);
        if (m.release_date) |rd| allocator.free(rd);
    };

    var title: []const u8 = std.fs.path.basename(info.file_path);
    const lib_id_str = try std.fmt.allocPrint(allocator, "{d}", .{info.library_id});
    defer allocator.free(lib_id_str);
    const lib_opt = library_mod.getLibraryById(database, allocator, info.library_id) catch null;
    defer if (lib_opt) |lib| {
        allocator.free(lib.name);
        allocator.free(lib.path);
        allocator.free(lib.metadata_language);
        if (lib.ignore_patterns) |pat| allocator.free(pat);
    };
    const lib_name_raw = if (lib_opt) |lib| lib.name else "Library";
    const escaped_lib_name = try utils.escapeHtmlAlloc(allocator, lib_name_raw);
    defer allocator.free(escaped_lib_name);
    var overview: []const u8 = "No description available.";
    var release_date: []const u8 = "";
    var poster_style_buf = std.ArrayList(u8).empty;
    defer poster_style_buf.deinit(allocator);
    var backdrop_style_buf = std.ArrayList(u8).empty;
    defer backdrop_style_buf.deinit(allocator);

    try backdrop_style_buf.appendSlice(allocator, "background-color: #030308;");

    if (meta) |m| {
        if (m.title.len > 0) title = m.title;
        if (m.overview) |ov| overview = ov;
        if (m.release_date) |rd| release_date = rd;
        if (m.poster_path) |pp| {
            try poster_style_buf.appendSlice(allocator, "background-image: url('/images/posters/original");
            try utils.escapeHtml(&poster_style_buf, allocator, pp);
            try poster_style_buf.appendSlice(allocator, "');");
        }
        if (m.backdrop_path) |bp| {
            backdrop_style_buf.clearRetainingCapacity();
            try backdrop_style_buf.appendSlice(allocator, "background-image: url('/images/backdrops/original");
            try utils.escapeHtml(&backdrop_style_buf, allocator, bp);
            try backdrop_style_buf.appendSlice(allocator, "');");
        }
    }
    if (poster_style_buf.items.len == 0) {
        if (database.catalog) |cat| {
            if (cat.getMovieById(allocator, movie_id) catch null) |mov| {
                defer {
                    var mut = mov;
                    mut.deinit(allocator);
                }
                if (mov.has_thumb) {
                    var tbuf: [48]u8 = undefined;
                    if (utils.resolveArtworkPath(&tbuf, null, mov.has_thumb, 'm', movie_id)) |tpath| {
                        try poster_style_buf.appendSlice(allocator, "background-image: url('/images/posters/original");
                        try utils.escapeHtml(&poster_style_buf, allocator, tpath);
                        try poster_style_buf.appendSlice(allocator, "');");
                    }
                }
            }
        }
    }

    var play_url = std.ArrayList(u8).empty;
    defer play_url.deinit(allocator);
    const movie_id_str = try std.fmt.allocPrint(allocator, "/player?id={d}", .{movie_id});
    defer allocator.free(movie_id_str);
    try play_url.appendSlice(allocator, movie_id_str);

    var resume_btn_buf = std.ArrayList(u8).empty;
    defer resume_btn_buf.deinit(allocator);

    const resume_pos = logging_mod.getPlaybackProgress(database, username, movie_id) catch 0.0;
    if (resume_pos > 0.0) {
        const resume_btn = try std.fmt.allocPrint(allocator,
            \\                    <a href="{s}" class="play-btn-large resume-btn">
            \\                        <svg viewBox="0 0 24 24" fill="currentColor" width="22" height="22">
            \\                            <path d="M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm1 15h-2v-2h2v2zm0-4h-2V7h2v6z" />
            \\                        </svg>
            \\                        Resume
            \\                    </a>
        , .{play_url.items});
        defer allocator.free(resume_btn);
        try resume_btn_buf.appendSlice(allocator, resume_btn);
    }

    try play_url.appendSlice(allocator, "&start=0");

    // Fetch credits (cast & directors)
    const credits_opt = metadata_mod.getMovieCredits(database, allocator, movie_id) catch null;
    defer if (credits_opt) |cr| {
        for (cr) |*c| {
            var mut_c = c.*;
            mut_c.deinit(allocator);
        }
        allocator.free(cr);
    };
    const credits = credits_opt orelse &[_]db_mod.schema.MovieCredit{};

    var directors_buf = std.ArrayList(u8).empty;
    defer directors_buf.deinit(allocator);

    var cast_section_buf = std.ArrayList(u8).empty;
    defer cast_section_buf.deinit(allocator);

    var has_directors = false;
    for (credits) |c| {
        if (!c.is_cast and (c.job != null and std.mem.eql(u8, c.job.?, "Director"))) {
            if (!has_directors) {
                try directors_buf.appendSlice(allocator, "<span class=\"details-separator\">•</span><span class=\"details-director-label\">Directed by</span> ");
                has_directors = true;
            } else {
                try directors_buf.appendSlice(allocator, ", ");
            }
            var escaped_dir_name = std.ArrayList(u8).empty;
            defer escaped_dir_name.deinit(allocator);
            try utils.escapeHtml(&escaped_dir_name, allocator, c.name);

            const dir_html = try std.fmt.allocPrint(allocator, "<a href=\"/person?id={d}\" class=\"director-link\">{s}</a>", .{ c.person_id, escaped_dir_name.items });
            defer allocator.free(dir_html);
            try directors_buf.appendSlice(allocator, dir_html);
        }
    }

    var cast_count: usize = 0;
    for (credits) |c| {
        if (c.is_cast) cast_count += 1;
    }

    if (cast_count > 0) {
        try cast_section_buf.appendSlice(allocator,
            \\<section class="hub-section details-cast-section">
            \\    <div class="hub-section-header">
            \\        <div>
            \\            <h2 class="hub-section-title">Cast</h2>
            \\        </div>
            \\    </div>
            \\    <div class="cast-grid details-cast-grid">
        );

        for (credits) |c| {
            if (!c.is_cast) continue;

            const char_str = c.character orelse "";
            var person_opt: ?db_mod.schema.Person = null;
            defer if (person_opt) |*p| p.deinit(allocator);

            var profile_path = c.profile_path;
            if (profile_path == null) {
                if (metadata_mod.getPersonById(database, allocator, c.person_id) catch null) |p| {
                    person_opt = p;
                    profile_path = person_opt.?.profile_path;
                }
            }

            var escaped_cast_name = std.ArrayList(u8).empty;
            defer escaped_cast_name.deinit(allocator);
            try utils.escapeHtml(&escaped_cast_name, allocator, c.name);

            var escaped_char = std.ArrayList(u8).empty;
            defer escaped_char.deinit(allocator);
            try utils.escapeHtml(&escaped_char, allocator, char_str);

            if (profile_path) |p| {
                const safe_p_html = try utils.escapeHtmlAlloc(allocator, p);
                defer allocator.free(safe_p_html);
                const safe_p_js = try utils.escapeJsAttrAlloc(allocator, p);
                defer allocator.free(safe_p_js);

                const card_html = if (is_admin)
                    try std.fmt.allocPrint(allocator,
                        \\        <a href="/person?id={d}" class="cast-card">
                        \\            <div class="cast-avatar-wrapper">
                        \\                <img class="cast-avatar" src="/images/profiles/w185{s}" alt="{s}" loading="lazy" onerror="if(!this.dataset.triedTmdb){{this.dataset.triedTmdb='1';this.src='https://image.tmdb.org/t/p/w185{s}';fetch('/api/images/cache?path='+encodeURIComponent('{s}'),{{method:'POST',headers:{{'X-CSRF-Token':document.querySelector('meta[name=csrf-token]')?.content||''}}}}).catch(()=>{{}});}}else{{this.style.display='none';this.nextElementSibling.style.display='flex';}}">
                        \\                <div class="cast-avatar-placeholder" style="display:none;">
                        \\                    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" width="40" height="40">
                        \\                        <path d="M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2"></path>
                        \\                        <circle cx="12" cy="7" r="4"></circle>
                        \\                    </svg>
                        \\                </div>
                        \\            </div>
                        \\            <div class="cast-name">{s}</div>
                        \\            <div class="cast-character">{s}</div>
                        \\        </a>
                    , .{ c.person_id, safe_p_html, escaped_cast_name.items, safe_p_js, safe_p_js, escaped_cast_name.items, escaped_char.items })
                else
                    try std.fmt.allocPrint(allocator,
                        \\        <a href="/person?id={d}" class="cast-card">
                        \\            <div class="cast-avatar-wrapper">
                        \\                <img class="cast-avatar" src="/images/profiles/w185{s}" alt="{s}" loading="lazy" onerror="if(!this.dataset.triedTmdb){{this.dataset.triedTmdb='1';this.src='https://image.tmdb.org/t/p/w185{s}';}}else{{this.style.display='none';this.nextElementSibling.style.display='flex';}}">
                        \\                <div class="cast-avatar-placeholder" style="display:none;">
                        \\                    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" width="40" height="40">
                        \\                        <path d="M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2"></path>
                        \\                        <circle cx="12" cy="7" r="4"></circle>
                        \\                    </svg>
                        \\                </div>
                        \\            </div>
                        \\            <div class="cast-name">{s}</div>
                        \\            <div class="cast-character">{s}</div>
                        \\        </a>
                    , .{ c.person_id, safe_p_html, escaped_cast_name.items, safe_p_js, escaped_cast_name.items, escaped_char.items });
                defer allocator.free(card_html);
                try cast_section_buf.appendSlice(allocator, card_html);
            } else {
                const card_html = try std.fmt.allocPrint(allocator,
                    \\        <a href="/person?id={d}" class="cast-card">
                    \\            <div class="cast-avatar-wrapper">
                    \\                <div class="cast-avatar-placeholder">
                    \\                    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" width="40" height="40">
                    \\                        <path d="M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2"></path>
                    \\                        <circle cx="12" cy="7" r="4"></circle>
                    \\                    </svg>
                    \\                </div>
                    \\            </div>
                    \\            <div class="cast-name">{s}</div>
                    \\            <div class="cast-character">{s}</div>
                    \\        </a>
                , .{ c.person_id, escaped_cast_name.items, escaped_char.items });
                defer allocator.free(card_html);
                try cast_section_buf.appendSlice(allocator, card_html);
            }
        }

        try cast_section_buf.appendSlice(allocator,
            \\    </div>
            \\</section>
        );
    }

    var escaped_title = std.ArrayList(u8).empty;
    defer escaped_title.deinit(allocator);
    try utils.escapeHtml(&escaped_title, allocator, title);

    var escaped_overview = std.ArrayList(u8).empty;
    defer escaped_overview.deinit(allocator);
    try utils.escapeHtml(&escaped_overview, allocator, overview);

    const escaped_release_date = try utils.escapeHtmlAlloc(allocator, release_date);
    defer allocator.free(escaped_release_date);

    return try template_engine.render(allocator, template, .{
        .STYLE_CSS_URL = static_handler.style_css_url,
        .TITLE = escaped_title.items,
        .OVERVIEW = escaped_overview.items,
        .RELEASE_DATE = escaped_release_date,
        .DIRECTORS_HTML = directors_buf.items,
        .CAST_SECTION_HTML = cast_section_buf.items,
        .POSTER_STYLE = poster_style_buf.items,
        .BACKDROP_STYLE = backdrop_style_buf.items,
        .PLAY_URL = play_url.items,
        .RESUME_BTN = resume_btn_buf.items,
        .LIB_ID = lib_id_str,
        .LIBRARY_NAME = escaped_lib_name,
        .CSRF_TOKEN = csrf_token,
        .APP_VERSION = build_options.version,
    });
}
