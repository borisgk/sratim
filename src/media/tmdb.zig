const std = @import("std");

pub const types = @import("tmdb/types.zig");
pub const TmdbMovie = types.TmdbMovie;
pub const TmdbSearchResponse = types.TmdbSearchResponse;
pub const TmdbShow = types.TmdbShow;
pub const TmdbShowSearchResponse = types.TmdbShowSearchResponse;
pub const TmdbEpisode = types.TmdbEpisode;
pub const TmdbCastMember = types.TmdbCastMember;
pub const TmdbCrewMember = types.TmdbCrewMember;
pub const TmdbCreditsResponse = types.TmdbCreditsResponse;
pub const TmdbPersonDetails = types.TmdbPersonDetails;
pub const TmdbPersonMovieCast = types.TmdbPersonMovieCast;
pub const TmdbPersonMovieCrew = types.TmdbPersonMovieCrew;
pub const TmdbPersonMovieCredits = types.TmdbPersonMovieCredits;

pub const client = @import("tmdb/client.zig");
pub const movies = @import("tmdb/movies.zig");
pub const shows = @import("tmdb/shows.zig");
pub const episodes = @import("tmdb/episodes.zig");
pub const person = @import("tmdb/person.zig");
pub const images = @import("tmdb/images.zig");

pub const searchMovie = movies.searchMovie;
pub const fetchMovieDetails = movies.fetchMovieDetails;
pub const fetchMovieCredits = movies.fetchMovieCredits;
pub const fetchPersonDetails = person.fetchPersonDetails;
pub const buildFilmographyJson = person.buildFilmographyJson;
pub const FilmographyItem = person.FilmographyItem;
pub const searchShow = shows.searchShow;
pub const fetchShowDetails = shows.fetchShowDetails;
pub const fetchShowCredits = shows.fetchShowCredits;
pub const ParsedShowCredits = shows.ParsedShowCredits;
pub const fetchEpisode = episodes.fetchEpisode;
pub const downloadImages = images.downloadImages;
pub const downloadProfileImage = images.downloadProfileImage;
pub const downloadStillImage = images.downloadStillImage;

fn trimCleanTitleEnd(raw_name: []const u8, idx: usize) []const u8 {
    var name_end = idx;
    while (name_end > 0) {
        const last_char = raw_name[name_end - 1];
        if (last_char == ' ' or last_char == '.' or last_char == '(' or last_char == '[' or last_char == '-' or last_char == '_') {
            name_end -= 1;
        } else {
            break;
        }
    }
    return std.mem.trim(u8, raw_name[0..name_end], " \t\r\n.-_");
}

pub fn parseYearAndCleanName(allocator: std.mem.Allocator, raw_name: []const u8) !struct { clean: []const u8, year: ?[]const u8 } {
    var bracketed_year_idx: ?usize = null;
    var plain_year_idx: ?usize = null;

    var i: usize = 0;
    while (i + 4 <= raw_name.len) : (i += 1) {
        const prev_is_digit = i > 0 and std.ascii.isDigit(raw_name[i - 1]);
        const next_is_digit = (i + 4 < raw_name.len) and std.ascii.isDigit(raw_name[i + 4]);
        if (prev_is_digit or next_is_digit) continue;

        const slice = raw_name[i .. i + 4];
        var is_digit = true;
        for (slice) |c_val| {
            if (!std.ascii.isDigit(c_val)) {
                is_digit = false;
                break;
            }
        }
        if (!is_digit) continue;

        const year_val = std.fmt.parseInt(u32, slice, 10) catch continue;
        if (year_val < 1888 or year_val > 2099) continue;

        // Never strip a year if doing so would leave an empty title (e.g. "1917" or "2001") (MED-19)
        if (trimCleanTitleEnd(raw_name, i).len == 0) continue;

        const is_bracketed = i > 0 and (i + 4 < raw_name.len) and
            ((raw_name[i - 1] == '(' and raw_name[i + 4] == ')') or
                (raw_name[i - 1] == '[' and raw_name[i + 4] == ']'));

        if (is_bracketed) {
            bracketed_year_idx = i;
        } else {
            plain_year_idx = i;
        }
    }

    // Prefer explicit parenthesized/bracketed release year (e.g. "Blade Runner 2049 (2017)"),
    // otherwise take the last non-leading year token.
    const year_idx = bracketed_year_idx orelse plain_year_idx;

    if (year_idx) |idx| {
        const clean = trimCleanTitleEnd(raw_name, idx);
        const clean_dupe = try allocator.dupe(u8, clean);
        errdefer allocator.free(clean_dupe);
        std.mem.replaceScalar(u8, clean_dupe, '.', ' ');
        std.mem.replaceScalar(u8, clean_dupe, '_', ' ');

        const year = raw_name[idx .. idx + 4];

        return .{
            .clean = clean_dupe,
            .year = try allocator.dupe(u8, year),
        };
    }

    const clean = std.mem.trim(u8, raw_name, " \t\r\n.-_");
    const clean_dupe = try allocator.dupe(u8, clean);
    std.mem.replaceScalar(u8, clean_dupe, '.', ' ');
    std.mem.replaceScalar(u8, clean_dupe, '_', ' ');

    return .{
        .clean = clean_dupe,
        .year = null,
    };
}
