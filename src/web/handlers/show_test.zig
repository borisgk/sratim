const std = @import("std");
const template_engine = @import("../../core/template.zig");
const db_mod = @import("../../db/db.zig");
const logging_mod = @import("../../db/logging.zig");
const catalog_show = @import("../catalog/show.zig");
const thumbnailer = @import("../../media/native/thumbnailer.zig");

test "show template renders season tabs and cast when provided" {
    const allocator = std.testing.allocator;
    const template_str = @embedFile("../templates/show_view.html");

    // Multi-season render with Cast tab
    {
        const tabs_html =
            \\<div class="season-tabs-container">
            \\    <nav class="season-tabs" role="tablist" aria-label="Seasons">
            \\        <button type="button" role="tab" class="season-tab active" data-season="1" aria-selected="true" aria-controls="season-1">Season 1</button>
            \\        <button type="button" role="tab" class="season-tab" data-season="2" aria-selected="false" aria-controls="season-2">Season 2</button>
            \\        <button type="button" role="tab" class="season-tab" data-season="cast" aria-selected="false" aria-controls="season-cast">Cast</button>
            \\    </nav>
            \\</div>
        ;
        const seasons_html =
            \\<section class="season-section active" id="season-1" data-season="1">
            \\    <h2 class="season-heading">Season 1</h2>
            \\    <div class="episode-list">
            \\        <div class="episode-row" data-name="Pilot">Episode 1 - Pilot</div>
            \\    </div>
            \\</section>
            \\<section class="season-section" id="season-2" data-season="2" style="display: none;">
            \\    <h2 class="season-heading">Season 2</h2>
            \\    <div class="episode-list">
            \\        <div class="episode-row" data-name="Episode 1">Episode 1 - S2E1</div>
            \\    </div>
            \\</section>
        ;
        const cast_html =
            \\<section class="season-section show-cast-section" id="season-cast" data-season="cast" style="display: none;">
            \\    <h2 class="season-heading">Cast</h2>
            \\    <p class="show-creators"><span class="show-creators-label">Created by</span> <a href="/person?id=1" class="show-creator-link">Vince Gilligan</a></p>
            \\    <div class="cast-grid">
            \\        <a href="/person?id=17419" class="cast-card" data-name="Bryan Cranston" data-character="Walter White">
            \\            <div class="cast-avatar-wrapper"><div class="cast-avatar-placeholder"></div></div>
            \\            <div class="cast-name">Bryan Cranston</div>
            \\            <div class="cast-character">Walter White</div>
            \\        </a>
            \\    </div>
            \\</section>
        ;

        const rendered = try template_engine.render(allocator, template_str, .{
            .STYLE_CSS_URL = "/style.css?v=test",
            .SHOW_TITLE = "Test TV Show",
            .LIBRARY_ID = "42",
            .LIBRARY_NAME = "Shows",
            .SEASON_TABS_HTML = tabs_html,
            .SEASONS_HTML = seasons_html,
            .CAST_HTML = cast_html,
            .SHOW_BACKDROP_HTML = "",
            .ADMIN_ACTIONS_HTML = "",
            .CSRF_TOKEN = "",
        });
        defer allocator.free(rendered);

        try std.testing.expect(std.mem.indexOf(u8, rendered, "class=\"season-tabs-container\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "data-season=\"1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "data-season=\"2\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "data-season=\"cast\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "Bryan Cranston") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "Walter White") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "Vince Gilligan") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "switchSeason") != null);
    }

    // Single-season render with Cast tab
    {
        const tabs_html =
            \\<div class="season-tabs-container">
            \\    <nav class="season-tabs" role="tablist" aria-label="Seasons">
            \\        <button type="button" role="tab" class="season-tab active" data-season="1" aria-selected="true" aria-controls="season-1">Season 1</button>
            \\        <button type="button" role="tab" class="season-tab" data-season="cast" aria-selected="false" aria-controls="season-cast">Cast</button>
            \\    </nav>
            \\</div>
        ;
        const seasons_html =
            \\<section class="season-section active" id="season-1" data-season="1">
            \\    <h2 class="season-heading">Season 1</h2>
            \\    <div class="episode-list">
            \\        <div class="episode-row" data-name="Single Ep">Episode 1</div>
            \\    </div>
            \\</section>
        ;
        const cast_html =
            \\<section class="season-section show-cast-section" id="season-cast" data-season="cast" style="display: none;">
            \\    <h2 class="season-heading">Cast</h2>
            \\    <div class="cast-grid">
            \\        <a href="/person?id=123" class="cast-card" data-name="Actor Name" data-character="Role">
            \\            <div class="cast-avatar-wrapper"><div class="cast-avatar-placeholder"></div></div>
            \\            <div class="cast-name">Actor Name</div>
            \\            <div class="cast-character">Role</div>
            \\        </a>
            \\    </div>
            \\</section>
        ;

        const rendered = try template_engine.render(allocator, template_str, .{
            .STYLE_CSS_URL = "/style.css?v=test",
            .SHOW_TITLE = "Mini Series",
            .LIBRARY_ID = "42",
            .LIBRARY_NAME = "Shows",
            .SEASON_TABS_HTML = tabs_html,
            .SEASONS_HTML = seasons_html,
            .CAST_HTML = cast_html,
            .SHOW_BACKDROP_HTML = "",
            .ADMIN_ACTIONS_HTML = "",
            .CSRF_TOKEN = "",
        });
        defer allocator.free(rendered);

        try std.testing.expect(std.mem.indexOf(u8, rendered, "class=\"season-tabs-container\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "data-season=\"1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "data-season=\"cast\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "Actor Name") != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "Mini Series") != null);
    }
}

test "renderShowPage renders progress bar, resume/restart buttons, and watched badge by threshold" {
    const allocator = std.testing.allocator;

    const show = db_mod.schema.Show{
        .id = 10,
        .library_id = 1,
        .path = "shows/test",
        .title = "Test Show",
        .is_present = true,
    };

    const episodes = [_]db_mod.schema.Episode{
        .{ .id = 1, .show_id = 10, .file_path = "s01e01.mkv", .season = 1, .episode = 1, .title = "Unwatched Ep", .duration_sec = 1800.0, .is_present = true },
        .{ .id = 2, .show_id = 10, .file_path = "s01e02.mkv", .season = 1, .episode = 2, .title = "Brief Open Ep", .duration_sec = 1800.0, .is_present = true },
        .{ .id = 3, .show_id = 10, .file_path = "s01e03.mkv", .season = 1, .episode = 3, .title = "In Progress Ep", .duration_sec = 1800.0, .is_present = true },
        .{ .id = 4, .show_id = 10, .file_path = "s01e04.mkv", .season = 1, .episode = 4, .title = "Watched Ep", .duration_sec = 1800.0, .is_present = true },
    };

    const progress = [_]logging_mod.EpisodeProgressInfo{
        .{ .episode_id = 2, .position = 8.0, .duration = 1800.0 },
        .{ .episode_id = 3, .position = 872.0, .duration = 1800.0 },
        .{ .episode_id = 4, .position = 1750.0, .duration = 1800.0 },
    };

    const DummyCat = struct {
        pub fn getPersonById(_: @This(), _: std.mem.Allocator, _: i64) !?db_mod.schema.Person {
            return null;
        }
    };

    const html = try catalog_show.renderShowPage(
        allocator,
        show,
        &.{},
        &episodes,
        &progress,
        null,
        DummyCat{},
        false,
        "csrf_tok",
        null,
    );
    defer allocator.free(html);

    // Slice per-episode HTML sections using each row's opening marker
    const ep1_start = std.mem.indexOf(u8, html, "data-name=\"Unwatched Ep\"").?;
    const ep2_start = std.mem.indexOf(u8, html, "data-name=\"Brief Open Ep\"").?;
    const ep3_start = std.mem.indexOf(u8, html, "data-name=\"In Progress Ep\"").?;
    const ep4_start = std.mem.indexOf(u8, html, "data-name=\"Watched Ep\"").?;

    const ep1_chunk = html[ep1_start..ep2_start];
    const ep2_chunk = html[ep2_start..ep3_start];
    const ep3_chunk = html[ep3_start..ep4_start];
    const ep4_chunk = html[ep4_start..];

    try std.testing.expect(std.mem.indexOf(u8, ep1_chunk, "episode-actions") == null);
    try std.testing.expect(std.mem.indexOf(u8, ep1_chunk, "episode-watched-badge") == null);
    try std.testing.expect(std.mem.indexOf(u8, ep2_chunk, "episode-actions") == null);
    try std.testing.expect(std.mem.indexOf(u8, ep2_chunk, "episode-watched-badge") == null);
    try std.testing.expect(std.mem.indexOf(u8, ep2_chunk, "card-progress") == null);

    try std.testing.expect(std.mem.indexOf(u8, ep3_chunk, "card-progress") != null);
    try std.testing.expect(std.mem.indexOf(u8, ep3_chunk, "Resume 14:32") != null);
    try std.testing.expect(std.mem.indexOf(u8, ep3_chunk, "/player?episode_id=3&amp;start=0") != null);
    try std.testing.expect(std.mem.indexOf(u8, ep3_chunk, "Play from start") != null);

    try std.testing.expect(std.mem.indexOf(u8, ep4_chunk, "episode-watched-badge") != null);
    try std.testing.expect(std.mem.indexOf(u8, ep4_chunk, "Watched") != null);
    try std.testing.expect(std.mem.indexOf(u8, ep4_chunk, "episode-actions") == null);
}

test "renderShowPage keeps show hero backdrop original and serves episode stills as w300" {
    const allocator = std.testing.allocator;

    const show = db_mod.schema.Show{
        .id = 11,
        .library_id = 1,
        .path = "shows/art_test",
        .title = "Art Test Show",
        .backdrop_path = "/show_hero.jpg",
        .is_present = true,
    };

    const episodes = [_]db_mod.schema.Episode{
        .{ .id = 101, .show_id = 11, .file_path = "s01e01.mkv", .season = 1, .episode = 1, .title = "TMDB Still Ep", .still_path = "/ep_still.jpg", .is_present = true },
        .{ .id = 102, .show_id = 11, .file_path = "s01e02.mkv", .season = 1, .episode = 2, .title = "Local Thumb Ep", .still_path = null, .has_thumb = true, .is_present = true },
    };

    const DummyCat = struct {
        pub fn getPersonById(_: @This(), _: std.mem.Allocator, _: i64) !?db_mod.schema.Person {
            return null;
        }
    };

    const html = try catalog_show.renderShowPage(
        allocator,
        show,
        &.{},
        &episodes,
        &.{},
        null,
        DummyCat{},
        false,
        "csrf_tok",
        null,
    );
    defer allocator.free(html);

    // Show hero backdrop stays original
    try std.testing.expect(std.mem.indexOf(u8, html, "/images/backdrops/original/show_hero.jpg") != null);

    // Episode with TMDB still uses w300, never backdrops/original
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"/images/stills/w300/ep_still.jpg\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "/images/backdrops/original/ep_still.jpg") == null);

    // Episode with local extracted thumbnail uses /images/stills/w300/local_e_<id>_v<ver>.jpg
    var expected_local_buf: [96]u8 = undefined;
    const expected_local = try std.fmt.bufPrint(
        &expected_local_buf,
        "src=\"/images/stills/w300/local_e_102_v{d}.jpg\"",
        .{thumbnailer.CURRENT_THUMB_VERSION},
    );
    try std.testing.expect(std.mem.indexOf(u8, html, expected_local) != null);
}

test "renderShowPage honors requested_season and falls back to Season 1 when omitted or invalid" {
    const allocator = std.testing.allocator;

    const show = db_mod.schema.Show{
        .id = 12,
        .library_id = 1,
        .path = "shows/seasons_test",
        .title = "Multi Season Show",
        .is_present = true,
    };

    const episodes = [_]db_mod.schema.Episode{
        .{ .id = 10, .show_id = 12, .file_path = "s00e01.mkv", .season = 0, .episode = 1, .title = "Special Ep", .is_present = true },
        .{ .id = 11, .show_id = 12, .file_path = "s01e01.mkv", .season = 1, .episode = 1, .title = "Season 1 Ep", .is_present = true },
        .{ .id = 12, .show_id = 12, .file_path = "s02e01.mkv", .season = 2, .episode = 1, .title = "Season 2 Ep", .is_present = true },
        .{ .id = 15, .show_id = 12, .file_path = "s05e01.mkv", .season = 5, .episode = 1, .title = "Season 5 Ep", .is_present = true },
    };

    const DummyCat = struct {
        pub fn getPersonById(_: @This(), _: std.mem.Allocator, _: i64) !?db_mod.schema.Person {
            return null;
        }
    };

    // requested_season = 5 -> Season 5 active, Season 1 hidden, episode row has id & data-episode-id
    {
        const html = try catalog_show.renderShowPage(allocator, show, &.{}, &episodes, &.{}, null, DummyCat{}, false, "csrf_tok", 5);
        defer allocator.free(html);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-tab active\" data-season=\"5\" aria-selected=\"true\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-section active\" id=\"season-5\" data-season=\"5\">") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "id=\"season-1\" data-season=\"1\" style=\"display: none;\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "id=\"episode-15\" data-episode-id=\"15\"") != null);
    }

    // requested_season = 0 -> Specials active
    {
        const html = try catalog_show.renderShowPage(allocator, show, &.{}, &episodes, &.{}, null, DummyCat{}, false, "csrf_tok", 0);
        defer allocator.free(html);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-tab active\" data-season=\"0\" aria-selected=\"true\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-section active\" id=\"season-0\" data-season=\"0\">") != null);
    }

    // requested_season = 99 (invalid) -> fallback to Season 1 active
    {
        const html = try catalog_show.renderShowPage(allocator, show, &.{}, &episodes, &.{}, null, DummyCat{}, false, "csrf_tok", 99);
        defer allocator.free(html);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-tab active\" data-season=\"1\" aria-selected=\"true\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-section active\" id=\"season-1\" data-season=\"1\">") != null);
    }

    // requested_season = null -> Season 1 active
    {
        const html = try catalog_show.renderShowPage(allocator, show, &.{}, &episodes, &.{}, null, DummyCat{}, false, "csrf_tok", null);
        defer allocator.free(html);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-tab active\" data-season=\"1\" aria-selected=\"true\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "class=\"season-section active\" id=\"season-1\" data-season=\"1\">") != null);
    }
}
