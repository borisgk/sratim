const std = @import("std");
const main = @import("../main.zig");
const tmdb = @import("tmdb.zig");
const metadata_mod = @import("../db/metadata.zig");
const db_mod = @import("../db/db.zig");
const thumbnailer = @import("native/thumbnailer.zig");

pub fn startFetcherThread(
    allocator: std.mem.Allocator,
    io: std.Io,
    database: *db_mod.Database,
    token: ?[]const u8,
    proxy_url: ?[]const u8,
    shutdown_flag: *std.atomic.Value(bool),
) !?std.Thread {
    if (token == null or token.?.len == 0) {
        std.debug.print("TMDB metadata fetcher disabled (no token configured); local thumbnail extractor remains active.\n", .{});
    }

    // Spawn the thread (caller owns joining on shutdown)
    return try std.Thread.spawn(.{}, fetcherLoop, .{ allocator, io, database, token, proxy_url, shutdown_flag });
}

fn fetcherLoop(
    allocator: std.mem.Allocator,
    io: std.Io,
    database: *db_mod.Database,
    token_opt: ?[]const u8,
    proxy_url: ?[]const u8,
    shutdown_flag: *std.atomic.Value(bool),
) void {
    std.debug.print("Background metadata & thumbnail worker started.\n", .{});

    while (!shutdown_flag.load(.acquire)) {
        if (token_opt) |token| {
            if (token.len > 0) {
                if (!shutdown_flag.load(.acquire)) fetchMissingMovies(allocator, io, database, token, proxy_url);
                if (!shutdown_flag.load(.acquire)) fetchMissingShows(allocator, io, database, token, proxy_url);
                if (!shutdown_flag.load(.acquire)) fetchMissingEpisodes(allocator, io, database, token, proxy_url);
                if (!shutdown_flag.load(.acquire)) backfillMovieCredits(allocator, io, database, token, proxy_url);
                if (!shutdown_flag.load(.acquire)) backfillShowCredits(allocator, io, database, token, proxy_url);
                if (!shutdown_flag.load(.acquire)) refreshPersonDetails(allocator, io, database, token, proxy_url);
            }
        }
        if (!shutdown_flag.load(.acquire)) extractMissingThumbnails(allocator, io, database, shutdown_flag);

        // Sleep 30 seconds in 1-second increments so shutdown wakes promptly
        var elapsed: usize = 0;
        while (elapsed < 30 and !shutdown_flag.load(.acquire)) : (elapsed += 1) {
            io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch return;
        }
    }
}

fn fetchMissingMovies(allocator: std.mem.Allocator, io: std.Io, database: *db_mod.Database, token: []const u8, proxy_url: ?[]const u8) void {
    const missing = metadata_mod.getMoviesMissingMetadata(database, allocator) catch |err| {
        std.debug.print("TMDB fetcher error querying missing metadata: {}\n", .{err});
        return;
    };
    defer {
        for (missing) |movie| {
            allocator.free(movie.clean_name);
        }
        allocator.free(missing);
    }

    if (missing.len > 0) {
        std.debug.print("TMDB fetcher found {d} movies missing metadata.\n", .{missing.len});
    }

    for (missing) |movie| {
        std.debug.print("TMDB fetcher processing: {s}\n", .{movie.clean_name});

        const parsed_name = tmdb.parseYearAndCleanName(allocator, movie.clean_name) catch |err| {
            std.debug.print("Error parsing name for {s}: {}\n", .{ movie.clean_name, err });
            continue;
        };
        defer {
            if (parsed_name.clean.ptr != movie.clean_name.ptr) allocator.free(parsed_name.clean);
            if (parsed_name.year) |y| allocator.free(y);
        }

        var results = tmdb.searchMovie(allocator, io, parsed_name.clean, parsed_name.year, token, proxy_url) catch |err| {
            std.debug.print("TMDB fetcher error searching for {s}: {}\n", .{ movie.clean_name, err });
            io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch {};
            continue;
        };
        defer results.deinit();

        // Fallback: if a year was stripped (e.g. "Blade Runner 2049") and yielded 0 matches,
        // retry once with the full cleaned filename and no year filter before marking not_found (MED-19).
        if (results.value.results.len == 0 and parsed_name.year != null) {
            const full_clean = allocator.dupe(u8, std.mem.trim(u8, movie.clean_name, " \t\r\n.-_")) catch null;
            if (full_clean) |fc| {
                defer allocator.free(fc);
                std.mem.replaceScalar(u8, fc, '.', ' ');
                std.mem.replaceScalar(u8, fc, '_', ' ');
                if (tmdb.searchMovie(allocator, io, fc, null, token, proxy_url)) |fallback_res| {
                    results.deinit();
                    results = fallback_res;
                } else |_| {}
            }
        }

        if (results.value.results.len > 0) {
            const first = results.value.results[0];
            std.debug.print("TMDB fetcher found match: {s}\n", .{first.title});

            tmdb.downloadImages(allocator, io, first.poster_path, first.backdrop_path, proxy_url) catch |err| {
                std.debug.print("TMDB fetcher error downloading images for {s}: {}\n", .{ movie.clean_name, err });
            };

            metadata_mod.saveMetadataById(database, movie.id, first.id, first.title, first.overview, first.poster_path, first.backdrop_path, first.release_date) catch |err| {
                std.debug.print("TMDB fetcher error saving metadata for {s}: {}\n", .{ movie.clean_name, err });
            };

            if (tmdb.fetchMovieCredits(allocator, io, first.id, token, proxy_url)) |credits_parsed| {
                defer credits_parsed.deinit();
                const credits = credits_parsed.value;
                const cast_limit = @min(credits.cast.len, 20);
                for (credits.cast[0..cast_limit]) |c| {
                    if (c.profile_path) |p| {
                        tmdb.downloadProfileImage(allocator, io, p, proxy_url) catch {};
                    }
                }
                for (credits.crew) |cr| {
                    if (std.mem.eql(u8, cr.job, "Director")) {
                        if (cr.profile_path) |p| {
                            tmdb.downloadProfileImage(allocator, io, p, proxy_url) catch {};
                        }
                    }
                }
                metadata_mod.saveMovieCredits(database, movie.id, credits.cast, credits.crew) catch |err| {
                    std.debug.print("TMDB fetcher error saving credits for {s}: {}\n", .{ movie.clean_name, err });
                };
            } else |err| {
                std.debug.print("TMDB fetcher error fetching credits for {s}: {}\n", .{ movie.clean_name, err });
            }
        } else {
            std.debug.print("TMDB fetcher found NO MATCH for: {s}\n", .{movie.clean_name});
            metadata_mod.markMetadataNotFound(database, movie.id) catch |err| {
                std.debug.print("TMDB fetcher error marking not found for {s}: {}\n", .{ movie.clean_name, err });
            };
        }

        io.sleep(std.Io.Duration.fromMilliseconds(500), .awake) catch {};
    }
}

fn fetchMissingShows(allocator: std.mem.Allocator, io: std.Io, database: *db_mod.Database, token: []const u8, proxy_url: ?[]const u8) void {
    const missing_shows = metadata_mod.getShowsMissingMetadata(database, allocator) catch |err| {
        std.debug.print("TMDB fetcher error querying missing shows metadata: {}\n", .{err});
        return;
    };
    defer {
        for (missing_shows) |show| {
            allocator.free(show.clean_name);
        }
        allocator.free(missing_shows);
    }

    if (missing_shows.len > 0) {
        std.debug.print("TMDB fetcher found {d} shows missing metadata.\n", .{missing_shows.len});
    }

    for (missing_shows) |show| {
        std.debug.print("TMDB fetcher processing show: {s}\n", .{show.clean_name});

        const parsed_name = tmdb.parseYearAndCleanName(allocator, show.clean_name) catch |err| {
            std.debug.print("Error parsing name for show {s}: {}\n", .{ show.clean_name, err });
            continue;
        };
        defer {
            if (parsed_name.clean.ptr != show.clean_name.ptr) allocator.free(parsed_name.clean);
            if (parsed_name.year) |y| allocator.free(y);
        }

        const results = tmdb.searchShow(allocator, io, parsed_name.clean, parsed_name.year, token, proxy_url) catch |err| {
            std.debug.print("TMDB fetcher error searching for show {s}: {}\n", .{ show.clean_name, err });
            io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch {};
            continue;
        };
        defer results.deinit();

        if (results.value.results.len > 0) {
            const first = results.value.results[0];
            std.debug.print("TMDB fetcher found show match: {s}\n", .{first.name});

            tmdb.downloadImages(allocator, io, first.poster_path, first.backdrop_path, proxy_url) catch |err| {
                std.debug.print("TMDB fetcher error downloading images for show {s}: {}\n", .{ show.clean_name, err });
            };

            metadata_mod.saveShowMetadataById(database, show.id, first.id, first.name, first.overview, first.poster_path, first.backdrop_path, first.first_air_date) catch |err| {
                std.debug.print("TMDB fetcher error saving metadata for show {s}: {}\n", .{ show.clean_name, err });
            };
        } else {
            std.debug.print("TMDB fetcher found NO SHOW MATCH for: {s}\n", .{show.clean_name});
            metadata_mod.markShowMetadataNotFound(database, show.id) catch |err| {
                std.debug.print("TMDB fetcher error marking show not found for {s}: {}\n", .{ show.clean_name, err });
            };
        }

        io.sleep(std.Io.Duration.fromMilliseconds(500), .awake) catch {};
    }
}

fn fetchMissingEpisodes(allocator: std.mem.Allocator, io: std.Io, database: *db_mod.Database, token: []const u8, proxy_url: ?[]const u8) void {
    const missing_episodes = metadata_mod.getEpisodesMissingMetadata(database, allocator) catch |err| {
        std.debug.print("TMDB fetcher error querying missing episodes metadata: {}\n", .{err});
        return;
    };
    defer allocator.free(missing_episodes);

    if (missing_episodes.len > 0) {
        std.debug.print("TMDB fetcher found {d} episodes missing metadata.\n", .{missing_episodes.len});
    }

    for (missing_episodes) |ep| {
        std.debug.print("TMDB fetcher processing episode: Show {d}, S{d}E{d}\n", .{ ep.show_tmdb_id, ep.season, ep.episode });

        const results = tmdb.fetchEpisode(allocator, io, ep.show_tmdb_id, ep.season, ep.episode, token, proxy_url) catch |err| {
            if (err == error.NotFound) {
                std.debug.print("TMDB fetcher found NO EPISODE MATCH for: Show {d}, S{d}E{d}\n", .{ ep.show_tmdb_id, ep.season, ep.episode });
                metadata_mod.markEpisodeMetadataNotFound(database, ep.id) catch |e| {
                    std.debug.print("TMDB fetcher error marking episode not found: {}\n", .{e});
                };
            } else {
                std.debug.print("TMDB fetcher error searching for episode: {}\n", .{err});
                io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch {};
            }
            continue;
        };
        defer results.deinit();

        const episode_data = results.value;
        std.debug.print("TMDB fetcher found episode match: {s}\n", .{episode_data.name});

        if (episode_data.still_path) |sp| {
            tmdb.downloadStillImage(allocator, io, sp, proxy_url) catch |err| {
                std.debug.print("TMDB fetcher error downloading still for episode: {}\n", .{err});
            };
        }

        metadata_mod.saveEpisodeMetadataById(database, ep.id, episode_data.id, episode_data.name, episode_data.overview, episode_data.still_path) catch |err| {
            std.debug.print("TMDB fetcher error saving metadata for episode: {}\n", .{err});
        };

        io.sleep(std.Io.Duration.fromMilliseconds(500), .awake) catch {};
    }
}

fn backfillMovieCredits(allocator: std.mem.Allocator, io: std.Io, database: *db_mod.Database, token: []const u8, proxy_url: ?[]const u8) void {
    const missing_credits = metadata_mod.getMoviesMissingCredits(database, allocator) catch |err| {
        std.debug.print("TMDB fetcher error querying movies missing credits: {}\n", .{err});
        return;
    };
    defer {
        for (missing_credits) |*m| {
            var mut = m.*;
            mut.deinit(allocator);
        }
        allocator.free(missing_credits);
    }

    if (missing_credits.len == 0) return;

    std.debug.print("TMDB fetcher found {d} movies needing credits backfill.\n", .{missing_credits.len});
    for (missing_credits, 0..) |movie, idx| {
        const tmdb_id = movie.tmdb_id orelse {
            metadata_mod.markMovieCreditsFetched(database, movie.id);
            continue;
        };

        const display_title = movie.title orelse movie.clean_name;
        std.debug.print("TMDB backfilling credits [{d}/{d}]: {s} (TMDB ID {d})\n", .{
            idx + 1, missing_credits.len, display_title, tmdb_id,
        });

        if (tmdb.fetchMovieCredits(allocator, io, tmdb_id, token, proxy_url)) |credits_parsed| {
            defer credits_parsed.deinit();
            const credits = credits_parsed.value;

            const cast_limit = @min(credits.cast.len, 20);
            for (credits.cast[0..cast_limit]) |c| {
                if (c.profile_path) |p| {
                    tmdb.downloadProfileImage(allocator, io, p, proxy_url) catch {};
                }
            }
            for (credits.crew) |cr| {
                if (std.mem.eql(u8, cr.job, "Director")) {
                    if (cr.profile_path) |p| {
                        tmdb.downloadProfileImage(allocator, io, p, proxy_url) catch {};
                    }
                }
            }

            metadata_mod.saveMovieCredits(database, movie.id, credits.cast, credits.crew) catch |err| {
                std.debug.print("TMDB fetcher error saving credits for {s}: {}\n", .{ movie.clean_name, err });
            };
        } else |err| {
            std.debug.print("TMDB fetcher error fetching credits for {s}: {}\n", .{ movie.clean_name, err });
            if (err == error.NotFound) {
                metadata_mod.markMovieCreditsFetched(database, movie.id);
            }
        }

        io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch {};
    }
}

fn backfillShowCredits(allocator: std.mem.Allocator, io: std.Io, database: *db_mod.Database, token: []const u8, proxy_url: ?[]const u8) void {
    const missing_show_credits = metadata_mod.getShowsMissingCredits(database, allocator) catch |err| {
        std.debug.print("TMDB fetcher error querying shows missing credits: {}\n", .{err});
        return;
    };
    defer {
        for (missing_show_credits) |*s| {
            var mut = s.*;
            mut.deinit(allocator);
        }
        allocator.free(missing_show_credits);
    }

    if (missing_show_credits.len == 0) return;

    std.debug.print("TMDB fetcher found {d} shows needing credits backfill.\n", .{missing_show_credits.len});
    for (missing_show_credits, 0..) |show, idx| {
        const tmdb_id = show.tmdb_id orelse {
            metadata_mod.markShowCreditsFetched(database, show.id);
            continue;
        };

        const display_title = show.title;
        std.debug.print("TMDB backfilling show credits [{d}/{d}]: {s} (TMDB ID {d})\n", .{
            idx + 1, missing_show_credits.len, display_title, tmdb_id,
        });

        if (tmdb.fetchShowCredits(allocator, io, tmdb_id, token, proxy_url)) |credits_parsed| {
            defer credits_parsed.deinit();
            const credits = credits_parsed.value;

            const cast_limit = @min(credits.cast.len, 20);
            for (credits.cast[0..cast_limit]) |c| {
                if (c.profile_path) |p| {
                    tmdb.downloadProfileImage(allocator, io, p, proxy_url) catch {};
                }
            }
            for (credits.crew) |cr| {
                if (std.mem.eql(u8, cr.job, "Director") or
                    std.mem.eql(u8, cr.job, "Creator") or
                    std.mem.eql(u8, cr.job, "Series Director"))
                {
                    if (cr.profile_path) |p| {
                        tmdb.downloadProfileImage(allocator, io, p, proxy_url) catch {};
                    }
                }
            }

            metadata_mod.saveShowCredits(database, show.id, credits.cast, credits.crew) catch |err| {
                std.debug.print("TMDB fetcher error saving credits for show {s}: {}\n", .{ show.title, err });
                metadata_mod.markShowCreditsFetched(database, show.id);
            };
        } else |err| {
            std.debug.print("TMDB fetcher error fetching credits for show {s}: {}\n", .{ show.title, err });
            if (err == error.NotFound) {
                metadata_mod.markShowCreditsFetched(database, show.id);
            }
        }

        io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch {};
    }
}

fn refreshPersonDetails(allocator: std.mem.Allocator, io: std.Io, database: *db_mod.Database, token: []const u8, proxy_url: ?[]const u8) void {
    const refresh_people = metadata_mod.getPeopleNeedingRefresh(database, allocator, 30 * 24 * 3600) catch |err| {
        std.debug.print("TMDB fetcher error querying person refresh candidates: {}\n", .{err});
        return;
    };
    defer {
        for (refresh_people) |*p| {
            var mut_p = p.*;
            mut_p.deinit(allocator);
        }
        allocator.free(refresh_people);
    }

    if (refresh_people.len == 0) return;

    std.debug.print("TMDB fetcher found {d} persons needing details backfill or refresh.\n", .{refresh_people.len});
    var stale_count: usize = 0;
    const max_stale_per_pass: usize = 10;
    var fetched_count: usize = 0;
    const max_total_per_pass: usize = 20;

    for (refresh_people, 0..) |person, idx| {
        if (fetched_count >= max_total_per_pass) break;
        const is_stale = person.details_fetched;
        if (is_stale) {
            if (stale_count >= max_stale_per_pass) continue;
            stale_count += 1;
        }
        fetched_count += 1;

        std.debug.print("TMDB {s} person details [{d}/{d}]: {s} (ID {d})\n", .{
            if (is_stale) "refreshing" else "backfilling",
            idx + 1,
            refresh_people.len,
            person.name,
            person.id,
        });

        if (tmdb.fetchPersonDetails(allocator, io, person.id, token, proxy_url)) |details_parsed| {
            defer details_parsed.deinit();
            const d = details_parsed.value;

            var filmography_json: ?[]const u8 = null;
            defer if (filmography_json) |fj| allocator.free(fj);

            if (d.movie_credits) |credits| {
                filmography_json = tmdb.buildFilmographyJson(allocator, credits) catch null;
            }

            metadata_mod.savePersonDetails(
                database,
                person.id,
                d.biography,
                d.birthday,
                d.deathday,
                d.place_of_birth,
                d.imdb_id,
                filmography_json,
            ) catch |err| {
                std.debug.print("TMDB fetcher error saving person details for {s}: {}\n", .{ person.name, err });
            };

            if (d.profile_path) |prof| {
                metadata_mod.updatePersonProfilePath(database, person.id, prof) catch {};
                tmdb.downloadProfileImage(allocator, io, prof, proxy_url) catch {};
            } else if (person.profile_path) |prof| {
                tmdb.downloadProfileImage(allocator, io, prof, proxy_url) catch {};
            }
        } else |err| {
            std.debug.print("TMDB fetcher error fetching details for {s}: {}\n", .{ person.name, err });
            if (err == error.NotFound) {
                metadata_mod.markPersonDetailsFetched(database, person.id);
            }
        }

        io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch {};
    }
}

/// Joins a library-relative media path with its library root (absolute paths pass through).
fn resolveLibraryMediaPathZ(allocator: std.mem.Allocator, cat: anytype, library_id: i64, rel_file_path: []const u8) ![:0]u8 {
    if (std.fs.path.isAbsolute(rel_file_path)) return try allocator.dupeSentinel(u8, rel_file_path, 0);
    var lib = (try cat.getLibraryById(allocator, library_id)) orelse return error.LibraryNotFound;
    defer lib.deinit(allocator);
    const joined = try std.fs.path.join(allocator, &.{ lib.path, rel_file_path });
    defer allocator.free(joined);
    return try allocator.dupeSentinel(u8, joined, 0);
}

fn isTransientThumbError(err: anyerror) bool {
    return err == error.FileNotFound or err == error.AccessDenied or err == error.OutOfMemory or
        err == error.LibraryNotFound or err == error.SystemResources;
}

/// Throttled background pass that extracts Pure Zig local thumbnails for movies,
/// `.Other` videos, episodes, and shows that lack TMDb artwork.
fn extractMissingThumbnails(
    allocator: std.mem.Allocator,
    io: std.Io,
    database: *db_mod.Database,
    shutdown_flag: *std.atomic.Value(bool),
) void {
    const cat = database.catalog orelse return;
    const version = thumbnailer.CURRENT_THUMB_VERSION;
    const MAX_PER_CYCLE: usize = 6;
    var processed: usize = 0;
    var changed = false;

    // 1. Movies & .Other videos missing poster_path
    if (processed < MAX_PER_CYCLE and !shutdown_flag.load(.acquire)) {
        if (cat.getMoviesNeedingThumb(allocator, version, MAX_PER_CYCLE - processed)) |movies| {
            defer {
                for (movies) |*m| {
                    var mut = m.*;
                    mut.deinit(allocator);
                }
                allocator.free(movies);
            }
            for (movies) |m| {
                if (shutdown_flag.load(.acquire)) break;
                const path_z = resolveLibraryMediaPathZ(allocator, cat, m.library_id, m.file_path) catch |err| {
                    std.debug.print("Thumbnail extractor cannot resolve movie {d} path: {}\n", .{ m.id, err });
                    continue;
                };
                defer allocator.free(path_z);

                var rel_buf: [64]u8 = undefined;
                const rel_path = std.fmt.bufPrint(&rel_buf, "cache/thumbs/m_{d}.jpg", .{m.id}) catch continue;

                const ok = if (thumbnailer.extractThumbnailToDir(io, allocator, path_z, .poster_2_3, main.app_dir, rel_path)) |_| true else |err| blk: {
                    std.debug.print("Thumbnail extractor skipped movie {d} ({s}): {}\n", .{ m.id, m.clean_name, err });
                    if (isTransientThumbError(err)) continue;
                    break :blk false;
                };
                cat.setMovieThumbState(m.id, ok, version);
                changed = true;
                processed += 1;
                io.sleep(std.Io.Duration.fromMilliseconds(50), .awake) catch break;
            }
        } else |_| {}
    }

    // 2. Episodes missing still_path
    if (processed < MAX_PER_CYCLE and !shutdown_flag.load(.acquire)) {
        if (cat.getEpisodesNeedingThumb(allocator, version, MAX_PER_CYCLE - processed)) |episodes| {
            defer {
                for (episodes) |*ep| {
                    var mut = ep.*;
                    mut.deinit(allocator);
                }
                allocator.free(episodes);
            }
            for (episodes) |ep| {
                if (shutdown_flag.load(.acquire)) break;
                var ep_show = (cat.getShowById(allocator, ep.show_id) catch null) orelse continue;
                defer ep_show.deinit(allocator);
                const path_z = resolveLibraryMediaPathZ(allocator, cat, ep_show.library_id, ep.file_path) catch |err| {
                    std.debug.print("Thumbnail extractor cannot resolve episode {d} path: {}\n", .{ ep.id, err });
                    continue;
                };
                defer allocator.free(path_z);

                var rel_buf: [64]u8 = undefined;
                const rel_path = std.fmt.bufPrint(&rel_buf, "cache/thumbs/e_{d}.jpg", .{ep.id}) catch continue;

                const ok = if (thumbnailer.extractThumbnailToDir(io, allocator, path_z, .still_16_9, main.app_dir, rel_path)) |_| true else |err| blk: {
                    std.debug.print("Thumbnail extractor skipped episode {d}: {}\n", .{ ep.id, err });
                    if (isTransientThumbError(err)) continue;
                    break :blk false;
                };
                cat.setEpisodeThumbState(ep.id, ok, version);
                changed = true;
                processed += 1;
                io.sleep(std.Io.Duration.fromMilliseconds(50), .awake) catch break;
            }
        } else |_| {}
    }

    // 3. Shows missing poster_path (extracted from earliest present episode)
    if (processed < MAX_PER_CYCLE and !shutdown_flag.load(.acquire)) {
        if (cat.getShowsNeedingThumb(allocator, version, MAX_PER_CYCLE - processed)) |shows| {
            defer {
                for (shows) |*s| {
                    var mut = s.*;
                    mut.deinit(allocator);
                }
                allocator.free(shows);
            }
            for (shows) |s| {
                if (shutdown_flag.load(.acquire)) break;
                const path_z = resolveLibraryMediaPathZ(allocator, cat, s.library_id, s.sample_file_path) catch |err| {
                    std.debug.print("Thumbnail extractor cannot resolve show {d} path: {}\n", .{ s.show_id, err });
                    continue;
                };
                defer allocator.free(path_z);

                var rel_buf: [64]u8 = undefined;
                const rel_path = std.fmt.bufPrint(&rel_buf, "cache/thumbs/s_{d}.jpg", .{s.show_id}) catch continue;

                const ok = if (thumbnailer.extractThumbnailToDir(io, allocator, path_z, .poster_2_3, main.app_dir, rel_path)) |_| true else |err| blk: {
                    std.debug.print("Thumbnail extractor skipped show {d}: {}\n", .{ s.show_id, err });
                    if (isTransientThumbError(err)) continue;
                    break :blk false;
                };
                cat.setShowThumbState(s.show_id, ok, version);
                changed = true;
                processed += 1;
                io.sleep(std.Io.Duration.fromMilliseconds(50), .awake) catch break;
            }
        } else |_| {}
    }

    if (changed) {
        cat.snapshot() catch {};
    }
}
