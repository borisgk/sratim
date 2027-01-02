const std = @import("std");
const schema = @import("schema.zig");
const engine = @import("engine.zig");
const logs_engine = @import("logs_engine.zig");
pub const core = @import("core/mod.zig");
comptime {
    std.testing.refAllDecls(core.zembed);
}

test "SratimStorage: CRUD, concurrency, and snapshot roundtrip" {
    const testing = std.testing;
    const allocator = testing.allocator;
    try std.Io.Dir.cwd().createDirPath(testing.io, "tmp");

    const snap_path = "tmp/test_sratim.json";
    const wal_path = "tmp/test_sratim.wal";
    const persons_dir = "tmp/test_sratim_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    // 1. Create Users
    const admin_id = try storage.createUser("admin", "hash123", "salt123", true);
    try testing.expectEqual(@as(i64, 1), admin_id);
    try testing.expect(storage.isUserAdmin("admin"));

    var user_lookup = (try storage.getUser(allocator, "admin")) orelse return error.TestFailed;
    defer user_lookup.deinit(allocator);
    try testing.expectEqualStrings("admin", user_lookup.username);
    try testing.expect(user_lookup.is_admin);

    // 1b. Session revocation, role sync & owned-clone lifetime safety (WEB-06, STOR-01)
    const bob_id = try storage.createUser("bob", "hash1", "salt1", true);
    try storage.createSession("tok_bob", "bob", true, 9_999_999_999);
    try storage.toggleAdminRole(bob_id);
    {
        var bob_sess = (try storage.getSession(allocator, "tok_bob")) orelse return error.TestFailed;
        defer bob_sess.deinit(allocator);
        try testing.expect(!bob_sess.is_admin);
        // Mutating/deleting the user while caller holds cloned User/Session must not invalidate them (STOR-01)
        var bob_clone = (try storage.getUser(allocator, "bob")) orelse return error.TestFailed;
        defer bob_clone.deinit(allocator);
        try storage.updateUserPasswordById(bob_id, "hash2", "salt2");
        try testing.expectEqualStrings("hash1", bob_clone.password_hash);
        try testing.expectEqualStrings("bob", bob_sess.username);
    }
    try testing.expect((try storage.getSession(allocator, "tok_bob")) == null);
    try storage.createSession("tok_bob2", "bob", false, 9_999_999_999);
    try storage.deleteUserById(bob_id);
    try testing.expect((try storage.getSession(allocator, "tok_bob2")) == null);

    // 2. Create Library
    const lib = try storage.addLibrary("Action Movies", "/path/to/movies", .Movies);
    try testing.expectEqual(@as(i64, 1), lib.id);
    try testing.expectEqualStrings("Action Movies", lib.name);
    try testing.expectEqual(schema.LibraryType.Movies, lib.lib_type);

    // 3. Add Movie
    const mov = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib.id,
        .file_path = "/path/to/movies/Matrix.mkv",
        .clean_name = "The Matrix",
        .title = "The Matrix",
        .is_present = true,
    });
    try testing.expectEqual(@as(i64, 1), mov);

    // 4. Add Show and Episode
    const show_id = try storage.addOrUpdateShow(.{
        .id = 0,
        .library_id = lib.id,
        .path = "/path/to/shows/Breaking Bad",
        .title = "Breaking Bad",
        .is_present = true,
    });
    try testing.expectEqual(@as(i64, 1), show_id);

    const ep_id = try storage.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = show_id,
        .season = 1,
        .episode = 1,
        .file_path = "/path/to/shows/Breaking Bad/S01E01.mkv",
        .title = "Pilot",
        .is_present = true,
    });
    try testing.expectEqual(@as(i64, 1), ep_id);

    // 5. Test Snapshot Save
    try storage.snapshot();

    // 6. Test Loading into clean storage instance
    var restored = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer restored.deinit();

    const loaded = try restored.load();
    try testing.expect(loaded);
    try testing.expectEqual(@as(usize, 1), restored.countUsers());
    try testing.expectEqual(@as(usize, 1), restored.countLibraries());
    try testing.expectEqual(@as(usize, 1), restored.countMovies());
    try testing.expectEqual(@as(usize, 1), restored.countShows());
    try testing.expectEqual(@as(usize, 1), restored.countEpisodes());

    const restored_movie = (try restored.getMovieById(allocator, 1)).?;
    defer {
        var rm = restored_movie;
        rm.deinit(allocator);
    }
    try testing.expectEqualStrings("The Matrix", restored_movie.title.?);
}

test "SratimStorage: renameLibrary updates name, preserves snapshot, and validates inputs" {
    const testing = std.testing;
    const allocator = testing.allocator;
    try std.Io.Dir.cwd().createDirPath(testing.io, "tmp");

    const snap_path = "tmp/test_rename_lib.json";
    const wal_path = "tmp/test_rename_lib.wal";
    const persons_dir = "tmp/test_rename_lib_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("Old Name", "/path/to/media", .Movies);
    try testing.expectEqualStrings("Old Name", lib.name);

    // Error on empty or whitespace name
    try testing.expectError(error.EmptyLibraryName, storage.renameLibrary(lib.id, ""));
    try testing.expectError(error.EmptyLibraryName, storage.renameLibrary(lib.id, "   \t \n "));

    // Error on non-existent ID
    try testing.expectError(error.LibraryNotFound, storage.renameLibrary(9999, "New Name"));

    // Success rename
    try storage.renameLibrary(lib.id, "  New Blockbusters  ");

    const fetched = (try storage.getLibraryById(allocator, lib.id)).?;
    defer {
        var f = fetched;
        f.deinit(allocator);
    }
    try testing.expectEqualStrings("New Blockbusters", fetched.name);
    try testing.expect(fetched.updated_at >= lib.updated_at);

    // Test snapshot persistence roundtrip
    try storage.snapshot();

    var restored = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer restored.deinit();

    const loaded = try restored.load();
    try testing.expect(loaded);

    const restored_lib = (try restored.getLibraryById(allocator, lib.id)).?;
    defer {
        var rl = restored_lib;
        rl.deinit(allocator);
    }
    try testing.expectEqualStrings("New Blockbusters", restored_lib.name);
}

test "SratimStorage: Credits, Persons, and filmography lookups" {
    const testing = std.testing;
    const allocator = testing.allocator;
    try std.Io.Dir.cwd().createDirPath(testing.io, "tmp");

    const snap_path = "tmp/test_credits.json";
    const wal_path = "tmp/test_credits.wal";
    const persons_dir = "tmp/test_credits_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    // 1. Create a movie
    const lib = try storage.addLibrary("Movies", "/movies", .Movies);
    const mov_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib.id,
        .file_path = "/movies/Inception.mkv",
        .clean_name = "Inception",
        .is_present = true,
    });

    // 2. Add Person (Leonardo DiCaprio - TMDB 6193) and Director (Christopher Nolan - TMDB 525)
    try storage.addOrUpdatePerson(.{
        .id = 6193,
        .name = "Leonardo DiCaprio",
        .profile_path = "/wo2tpe19lP71a399x47xVqUq8A.jpg",
        .known_for_department = "Acting",
    });
    try storage.addOrUpdatePerson(.{
        .id = 525,
        .name = "Christopher Nolan",
        .profile_path = "/xuAIuYSmsUzKlUMBFGVZaWsY3Z5.jpg",
        .known_for_department = "Directing",
    });

    // 3. Add Credits
    _ = try storage.addMovieCredit(.{
        .id = 0,
        .movie_id = mov_id,
        .person_id = 6193,
        .name = "Leonardo DiCaprio",
        .character = "Dom Cobb",
        .department = "Acting",
        .profile_path = "/wo2tpe19lP71a399x47xVqUq8A.jpg",
        .order = 0,
        .is_cast = true,
    });
    _ = try storage.addMovieCredit(.{
        .id = 0,
        .movie_id = mov_id,
        .person_id = 525,
        .name = "Christopher Nolan",
        .job = "Director",
        .department = "Directing",
        .profile_path = "/xuAIuYSmsUzKlUMBFGVZaWsY3Z5.jpg",
        .order = 0,
        .is_cast = false,
    });

    // 4. Query Credits for movie
    const credits = try storage.getCreditsByMovie(allocator, mov_id);
    defer {
        for (credits) |*c| c.deinit(allocator);
        allocator.free(credits);
    }
    try testing.expectEqual(@as(usize, 2), credits.len);
    try testing.expect(credits[0].is_cast); // Cast first
    try testing.expectEqualStrings("Leonardo DiCaprio", credits[0].name);
    try testing.expectEqualStrings("Dom Cobb", credits[0].character.?);
    try testing.expect(!credits[1].is_cast); // Crew next
    try testing.expectEqualStrings("Christopher Nolan", credits[1].name);

    // 5. Query filmography by person
    const nolan_movies = try storage.getMoviesByPerson(allocator, 525);
    defer {
        for (nolan_movies) |*m| m.deinit(allocator);
        allocator.free(nolan_movies);
    }
    try testing.expectEqual(@as(usize, 1), nolan_movies.len);
    try testing.expectEqualStrings("Inception", nolan_movies[0].clean_name);

    // 6. Snapshot roundtrip
    try storage.snapshot();

    var restored = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer restored.deinit();
    const loaded = try restored.load();
    try testing.expect(loaded);

    const leo_person = (try restored.getPersonById(allocator, 6193)).?;
    defer {
        var p = leo_person;
        p.deinit(allocator);
    }
    try testing.expectEqualStrings("Leonardo DiCaprio", leo_person.name);

    const restored_credits = try restored.getCreditsByMovie(allocator, mov_id);
    defer {
        for (restored_credits) |*c| c.deinit(allocator);
        allocator.free(restored_credits);
    }
    try testing.expectEqual(@as(usize, 2), restored_credits.len);

    var people_map = try restored.getMoviePeopleNamesMap(allocator);
    defer {
        var it = people_map.iterator();
        while (it.next()) |e| allocator.free(e.value_ptr.*);
        people_map.deinit();
    }
    try testing.expect(people_map.contains(mov_id));
    const names = people_map.get(mov_id).?;
    try testing.expect(std.mem.indexOf(u8, names, "Leonardo DiCaprio") != null);
    try testing.expect(std.mem.indexOf(u8, names, "Christopher Nolan") != null);
}

test "SratimStorage: Credits backfill tracking and querying" {
    const testing = std.testing;
    const allocator = testing.allocator;
    try std.Io.Dir.cwd().createDirPath(testing.io, "tmp");

    const snap_path = "tmp/test_backfill.json";
    const wal_path = "tmp/test_backfill.wal";
    const persons_dir = "tmp/test_backfill_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("Movies", "/tmp/movies", .Movies);
    const lib_id = lib.id;

    // Movie 1: has TMDB ID, no credits fetched
    const m1_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib_id,
        .file_path = "m1.mkv",
        .clean_name = "Movie 1",
        .tmdb_id = 100,
        .is_present = true,
        .credits_fetched = false,
    });

    // Movie 2: has TMDB ID, credits_fetched = true
    const m2_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib_id,
        .file_path = "m2.mkv",
        .clean_name = "Movie 2",
        .tmdb_id = 200,
        .is_present = true,
        .credits_fetched = true,
    });

    // Movie 3: has NO TMDB ID
    _ = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib_id,
        .file_path = "m3.mkv",
        .clean_name = "Movie 3",
        .tmdb_id = null,
        .is_present = true,
    });

    // Query missing credits -> only m1 should be returned
    const missing = try storage.getMoviesMissingCredits(allocator);
    defer {
        for (missing) |*m| m.deinit(allocator);
        allocator.free(missing);
    }
    try testing.expectEqual(@as(usize, 1), missing.len);
    try testing.expectEqual(m1_id, missing[0].id);

    // Mark m1 fetched
    storage.markMovieCreditsFetched(m1_id);

    // Query missing again -> should be 0
    const missing_after = try storage.getMoviesMissingCredits(allocator);
    defer {
        for (missing_after) |*m| m.deinit(allocator);
        allocator.free(missing_after);
    }
    try testing.expectEqual(@as(usize, 0), missing_after.len);

    // Test snapshot roundtrip preserves credits_fetched
    try storage.snapshot();

    var restored = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer restored.deinit();
    try testing.expect(try restored.load());

    const restored_m1 = (try restored.getMovieById(allocator, m1_id)).?;
    defer {
        var m = restored_m1;
        m.deinit(allocator);
    }
    try testing.expect(restored_m1.credits_fetched);

    const restored_m2 = (try restored.getMovieById(allocator, m2_id)).?;
    defer {
        var m = restored_m2;
        m.deinit(allocator);
    }
    try testing.expect(restored_m2.credits_fetched);
}

test "LogsStorage: Progress, logs, and recently watched" {
    const testing = std.testing;
    const allocator = testing.allocator;
    try std.Io.Dir.cwd().createDirPath(testing.io, "tmp");

    const snap_path = "tmp/test_logs.json";
    const wal_path = "tmp/test_logs.wal";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};

    var logs_storage = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
    defer logs_storage.deinit();

    // 1. Save and query progress
    try logs_storage.savePlaybackProgress("alice", 42, 120.5, 3600.0);
    const pos = logs_storage.getPlaybackProgress("alice", 42);
    try testing.expectApproxEqAbs(@as(f64, 120.5), pos, 0.01);

    // 2. Playback watch-time bucket (immediate in-place coalescing)
    try logs_storage.logPlaybackEvent("alice", 42, "start", 120.5);
    try logs_storage.logPlaybackEvent("alice", 42, "progress", 130.5);
    try logs_storage.logPlaybackEvent("alice", 42, "progress", 140.5);
    try logs_storage.logPlaybackEvent("alice", 42, "pause", 140.5); // no-op for watch-time buckets
    try testing.expectEqual(@as(usize, 1), logs_storage.watch_time_buckets.count());
    var wtb_it = logs_storage.watch_time_buckets.valueIterator();
    const bucket = wtb_it.next().?;
    try testing.expectEqual(@as(u64, 20), bucket.seconds_watched);
    try testing.expectEqual(@as(u64, 1), bucket.play_count);

    // 3. Recently watched
    const recent = try logs_storage.getRecentlyWatched(allocator, "alice", 10);
    defer allocator.free(recent);
    try testing.expectEqual(@as(usize, 1), recent.len);
    try testing.expectEqual(@as(i64, 42), recent[0].item_id);
    try testing.expectApproxEqAbs(@as(f64, 120.5), recent[0].position, 0.01);

    // 4. Snapshot roundtrip
    try logs_storage.snapshot();

    var restored = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
    defer restored.deinit();

    const loaded = try restored.load();
    try testing.expect(loaded);
    try testing.expectApproxEqAbs(@as(f64, 120.5), restored.getPlaybackProgress("alice", 42), 0.01);
    try testing.expectEqual(@as(usize, 1), restored.watch_time_buckets.count());
    var r_it = restored.watch_time_buckets.valueIterator();
    const r_bucket = r_it.next().?;
    try testing.expectEqual(@as(u64, 20), r_bucket.seconds_watched);
    try testing.expectEqual(@as(u64, 1), r_bucket.play_count);
}

test "LogsStorage: v1 logs.json migration folds raw playback_logs into watch_time_buckets" {
    const testing = std.testing;
    const allocator = testing.allocator;

    std.Io.Dir.cwd().createDirPath(testing.io, "tmp") catch {};
    const snap_path = "tmp/test_logs_v1_mig.json";
    const wal_path = "tmp/test_logs_v1_mig.wal";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};

    const v1_json =
        \\{
        \\  "version": 1,
        \\  "next_playback_log_id": 5,
        \\  "next_episode_log_id": 4,
        \\  "next_login_log_id": 1,
        \\  "playback_progress": [
        \\    {"username": "alice", "movie_id": 10, "position": 120.0, "duration": 3600.0, "updated_at": 1700000100}
        \\  ],
        \\  "episode_playback_progress": [],
        \\  "playback_logs": [
        \\    {"id": 1, "username": "alice", "movie_id": 10, "event_type": "start", "position": 0.0, "timestamp": 1700000000},
        \\    {"id": 2, "username": "alice", "movie_id": 10, "event_type": "progress", "position": 10.0, "timestamp": 1700000010},
        \\    {"id": 3, "username": "alice", "movie_id": 10, "event_type": "progress", "position": 20.0, "timestamp": 1700000020},
        \\    {"id": 4, "username": "alice", "movie_id": 10, "event_type": "pause", "position": 20.0, "timestamp": 1700000025}
        \\  ],
        \\  "episode_playback_logs": [
        \\    {"id": 1, "username": "bob", "episode_id": 99, "event_type": "start", "position": 0.0, "timestamp": 1700000000},
        \\    {"id": 2, "username": "bob", "episode_id": 99, "event_type": "progress", "position": 10.0, "timestamp": 1700000010},
        \\    {"id": 3, "username": "bob", "episode_id": 99, "event_type": "progress", "position": 20.0, "timestamp": 1700000020}
        \\  ],
        \\  "login_logs": []
        \\}
    ;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = snap_path, .data = v1_json });

    {
        var logs = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
        defer logs.deinit();
        try testing.expect(try logs.load());
        try testing.expectEqual(@as(usize, 2), logs.watch_time_buckets.count());
        try testing.expectApproxEqAbs(@as(f64, 120.0), logs.getPlaybackProgress("alice", 10), 0.01);
    }

    // Verify rewritten file is compact v2 without legacy playback_logs arrays
    const rewritten = try std.Io.Dir.cwd().readFileAlloc(testing.io, snap_path, allocator, std.Io.Limit.limited(1024 * 1024));
    defer allocator.free(rewritten);
    try testing.expect(std.mem.indexOf(u8, rewritten, "\"version\":2") != null);
    try testing.expect(std.mem.indexOf(u8, rewritten, "\"playback_logs\"") == null);
    try testing.expect(std.mem.indexOf(u8, rewritten, "\"watch_time_buckets\"") != null);

    // Reload compacted v2 and verify exact counts
    var reloaded = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
    defer reloaded.deinit();
    try testing.expect(try reloaded.load());
    try testing.expectEqual(@as(usize, 2), reloaded.watch_time_buckets.count());

    var total_sec: u64 = 0;
    var total_plays: u64 = 0;
    var it = reloaded.watch_time_buckets.valueIterator();
    while (it.next()) |b| {
        total_sec += b.seconds_watched;
        total_plays += b.play_count;
    }
    try testing.expectEqual(@as(u64, 40), total_sec);
    try testing.expectEqual(@as(u64, 2), total_plays);
}

test "LogsStorage: WAL crash recovery without snapshot" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_crash_logs.json";
    const wal_path = "tmp/test_crash_logs.wal";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};

    {
        var logs_storage = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
        defer logs_storage.deinitWithoutSnapshot();
        // Mutate in-memory and write WAL, but DO NOT snapshot
        try logs_storage.savePlaybackProgress("user1", 100, 450.0, 7200.0);
        try logs_storage.saveEpisodePlaybackProgress("user1", 200, 310.0, 3600.0);
        try logs_storage.logPlaybackEvent("user1", 100, "progress", 450.0);
    }

    // Recover from WAL
    var restored = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
    defer restored.deinit();

    const loaded = try restored.load();
    try testing.expect(loaded);
    try testing.expectApproxEqAbs(@as(f64, 450.0), restored.getPlaybackProgress("user1", 100), 0.01);
    try testing.expectApproxEqAbs(@as(f64, 310.0), restored.getEpisodePlaybackProgress("user1", 200), 0.01);

    const recent = try restored.getRecentlyWatched(allocator, "user1", 10);
    defer allocator.free(recent);
    try testing.expectEqual(@as(usize, 2), recent.len);
}

test "LogsStorage: Corrupted / truncated WAL tail recovery" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_corrupt_logs.json";
    const wal_path = "tmp/test_corrupt_logs.wal";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};

    {
        var logs_storage = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
        defer logs_storage.deinitWithoutSnapshot();
        try logs_storage.savePlaybackProgress("charlie", 88, 600.0, 1800.0);
    }

    // Append garbage / partial write to simulating mid-crash power failure
    const file = try std.Io.Dir.cwd().createFile(testing.io, wal_path, .{ .truncate = false });
    const offset = try file.length(testing.io);
    const garbage = [_]u8{ 'W', 'A', 'L', '1', 0xff, 0xff, 0x00, 0x00, 0x12, 0x34 };
    try file.writePositionalAll(testing.io, &garbage, offset);
    file.close(testing.io);

    // Reopen and ensure valid record before corruption is recovered safely
    var restored = logs_engine.LogsStorage.init(allocator, testing.io, snap_path, wal_path);
    defer restored.deinit();

    const loaded = try restored.load();
    try testing.expect(loaded);
    try testing.expectApproxEqAbs(@as(f64, 600.0), restored.getPlaybackProgress("charlie", 88), 0.01);
}

test "SratimStorage: JSON with missing array fields backwards compatibility" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_compat_sratim.json";
    const wal_path = "tmp/test_compat_sratim.wal";
    const persons_dir = "tmp/test_compat_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    // Minimal JSON with only version and next IDs, missing users, movies, etc.
    const minimal_json =
        \\{
        \\  "version": 1,
        \\  "next_user_id": 42
        \\}
    ;
    const file = try std.Io.Dir.cwd().createFile(testing.io, snap_path, .{});
    try file.writeStreamingAll(testing.io, minimal_json);
    file.close(testing.io);

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const loaded = try storage.load();
    try testing.expect(loaded);
    try testing.expectEqual(@as(i64, 42), storage.next_user_id);
    try testing.expectEqual(@as(usize, 0), storage.countUsers());
    try testing.expectEqual(@as(usize, 0), storage.countMovies());
}

test "SratimStorage: person extended details and backfill tracking" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_person_details.json";
    const wal_path = "tmp/test_person_details.wal";
    const persons_dir = "tmp/test_person_details_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    // Add a person without details
    try storage.addOrUpdatePerson(.{
        .id = 500,
        .name = "David Fincher",
        .known_for_department = "Directing",
    });

    // Should be reported in missing details
    const missing = try storage.getPeopleMissingDetails(allocator);
    defer {
        for (missing) |*p| {
            var mut_p = p.*;
            mut_p.deinit(allocator);
        }
        allocator.free(missing);
    }
    try testing.expectEqual(@as(usize, 1), missing.len);
    try testing.expectEqual(@as(i64, 500), missing[0].id);
    try testing.expect(!missing[0].details_fetched);

    // Save details (persisted to cold file on disk)
    try storage.savePersonDetails(
        500,
        "David Fincher bio",
        "1962-08-28",
        null,
        "Denver, Colorado, USA",
        "nm0000399",
        "[{\"id\":100,\"title\":\"Fight Club\"}]",
    );

    // Should no longer be missing
    const missing_after = try storage.getPeopleMissingDetails(allocator);
    defer {
        for (missing_after) |*p| {
            var mut_p = p.*;
            mut_p.deinit(allocator);
        }
        allocator.free(missing_after);
    }
    try testing.expectEqual(@as(usize, 0), missing_after.len);

    // Verify fetched person in memory
    const p_opt = try storage.getPersonById(allocator, 500);
    try testing.expect(p_opt != null);
    var p = p_opt.?;
    defer p.deinit(allocator);
    try testing.expect(p.details_fetched);
    try testing.expect(p.details_updated_at > 0);

    // Verify cold details retrieved from disk on-demand
    const details_parsed_opt = try storage.getPersonDetails(allocator, 500);
    try testing.expect(details_parsed_opt != null);
    var details_parsed = details_parsed_opt.?;
    defer details_parsed.deinit();
    const d = details_parsed.value;
    try testing.expectEqualStrings("David Fincher bio", d.biography.?);
    try testing.expectEqualStrings("1962-08-28", d.birthday.?);
    try testing.expectEqualStrings("Denver, Colorado, USA", d.place_of_birth.?);
    try testing.expectEqualStrings("nm0000399", d.imdb_id.?);
    try testing.expect(d.filmography_json != null);
}

test "Storage: getPeopleNeedingRefresh with jitter and priority ordering" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const snap_path = "tmp/test_refresh_snap.bin";
    const wal_path = "tmp/test_refresh_wal.bin";
    const persons_dir = "tmp/test_refresh_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const now = storage.now();
    const day: i64 = 86400;

    // Person 0: id % 21 == 0 -> jitter = -10 days -> effective TTL = 20 days
    try storage.addOrUpdatePerson(.{
        .id = 0,
        .name = "Person Early",
        .details_fetched = true,
        .details_updated_at = now - (25 * day), // age 25 days > 20 days -> STALE
    });

    // Person 20: id % 21 == 20 -> jitter = +10 days -> effective TTL = 40 days
    try storage.addOrUpdatePerson(.{
        .id = 20,
        .name = "Person Late",
        .details_fetched = true,
        .details_updated_at = now - (25 * day), // age 25 days < 40 days -> NOT STALE
    });

    // Person 99: unfetched (details_updated_at == 0)
    try storage.addOrUpdatePerson(.{
        .id = 99,
        .name = "Person Unfetched",
        .details_fetched = false,
        .details_updated_at = 0,
    });

    // Person 100: very stale (age 60 days)
    try storage.addOrUpdatePerson(.{
        .id = 100,
        .name = "Person Oldest",
        .details_fetched = true,
        .details_updated_at = now - (60 * day),
    });

    const needing = try storage.getPeopleNeedingRefresh(allocator, 30 * day);
    defer {
        for (needing) |*p| {
            var mut_p = p.*;
            mut_p.deinit(allocator);
        }
        allocator.free(needing);
    }

    // Person 20 should NOT be in the list (effective TTL is 40 days, age is only 25 days)
    // Person 99 (unfetched), Person 100 (60 days old), Person 0 (effective TTL 20 days, age 25 days) SHOULD be in the list
    try testing.expectEqual(@as(usize, 3), needing.len);

    // Unfetched should be first (highest priority)
    try testing.expectEqual(@as(i64, 99), needing[0].id);

    // Oldest fetched should be next (Person 100 with age 60 days before Person 0 with age 25 days)
    try testing.expectEqual(@as(i64, 100), needing[1].id);
    try testing.expectEqual(@as(i64, 0), needing[2].id);
}

test "SratimStorage: legacy person snapshot migration to disk files" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_migration.json";
    const wal_path = "tmp/test_migration.wal";
    const persons_dir = "tmp/test_migration_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    // Create a snapshot containing legacy person fields
    const legacy_json =
        \\{
        \\  "version": 1,
        \\  "next_user_id": 1,
        \\  "next_library_id": 1,
        \\  "next_movie_id": 1,
        \\  "next_show_id": 1,
        \\  "next_episode_id": 1,
        \\  "next_credit_id": 1,
        \\  "users": [],
        \\  "libraries": [],
        \\  "movies": [],
        \\  "shows": [],
        \\  "episodes": [],
        \\  "people": [
        \\    {
        \\      "id": 999,
        \\      "name": "Legacy Person",
        \\      "profile_path": "/legacy.jpg",
        \\      "known_for_department": "Acting",
        \\      "details_fetched": true,
        \\      "biography": "Legacy person bio",
        \\      "birthday": "1980-01-01",
        \\      "deathday": null,
        \\      "place_of_birth": "Legacy City",
        \\      "imdb_id": "nm9999999",
        \\      "filmography_json": "[{\"id\":1,\"title\":\"Legacy Film\"}]",
        \\      "details_updated_at": 123456789
        \\    }
        \\  ],
        \\  "movie_credits": []
        \\}
    ;
    const file = try std.Io.Dir.cwd().createFile(testing.io, snap_path, .{});
    try file.writeStreamingAll(testing.io, legacy_json);
    file.close(testing.io);

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const loaded = try storage.load();
    try testing.expect(loaded);

    // In-memory person should exist and have details_fetched = true
    const p_opt = try storage.getPersonById(allocator, 999);
    try testing.expect(p_opt != null);
    var p = p_opt.?;
    defer p.deinit(allocator);
    try testing.expect(p.details_fetched);
    try testing.expectEqual(@as(i64, 123456789), p.details_updated_at);
    try testing.expectEqualStrings("Legacy Person", p.name);

    // Cold file should have been migrated to disk!
    const cold_details = try storage.getPersonDetails(allocator, 999);
    try testing.expect(cold_details != null);
    var details = cold_details.?;
    defer details.deinit();
    try testing.expectEqualStrings("Legacy person bio", details.value.biography.?);
    try testing.expectEqualStrings("1980-01-01", details.value.birthday.?);
    try testing.expectEqualStrings("Legacy City", details.value.place_of_birth.?);
    try testing.expectEqualStrings("nm9999999", details.value.imdb_id.?);
    try testing.expectEqualStrings("[{\"id\":1,\"title\":\"Legacy Film\"}]", details.value.filmography_json.?);

    // Now call snapshot() and verify the saved JSON does NOT contain biography in persons
    try storage.snapshot();

    // Verify snapshot file doesn't contain biography
    const content = try std.Io.Dir.cwd().readFileAlloc(testing.io, snap_path, allocator, std.Io.Limit.limited(1024 * 1024));
    defer allocator.free(content);
    try testing.expect(std.mem.indexOf(u8, content, "Legacy person bio") == null);
}

test "SratimStorage: legacy snapshot without details_updated_at is migrated and NOT re-backfilled" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_no_updated_at.json";
    const wal_path = "tmp/test_no_updated_at.wal";
    const persons_dir = "tmp/test_no_updated_at_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    // Legacy JSON from commit 8535a27: details_fetched = true, biography present, NO details_updated_at field
    const legacy_json =
        \\{
        \\  "version": 1,
        \\  "next_user_id": 1,
        \\  "next_library_id": 1,
        \\  "next_movie_id": 1,
        \\  "next_show_id": 1,
        \\  "next_episode_id": 1,
        \\  "next_credit_id": 1,
        \\  "users": [],
        \\  "libraries": [],
        \\  "movies": [],
        \\  "shows": [],
        \\  "episodes": [],
        \\  "people": [
        \\    {
        \\      "id": 888,
        \\      "name": "Christopher Nolan",
        \\      "profile_path": "/nolan.jpg",
        \\      "known_for_department": "Directing",
        \\      "details_fetched": true,
        \\      "biography": "Christopher Nolan was born in London...",
        \\      "birthday": "1970-07-30",
        \\      "filmography_json": "[{\"id\":157336,\"title\":\"Interstellar\"}]"
        \\    }
        \\  ],
        \\  "movie_credits": []
        \\}
    ;
    const file = try std.Io.Dir.cwd().createFile(testing.io, snap_path, .{});
    try file.writeStreamingAll(testing.io, legacy_json);
    file.close(testing.io);

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const loaded = try storage.load();
    try testing.expect(loaded);

    // 1. In-memory person should exist and have details_fetched = true AND details_updated_at > 0
    const p_opt = try storage.getPersonById(allocator, 888);
    try testing.expect(p_opt != null);
    var p = p_opt.?;
    defer p.deinit(allocator);
    try testing.expect(p.details_fetched);
    try testing.expect(p.details_updated_at > 0);

    // 2. Cold file should exist on disk
    const cold_details = try storage.getPersonDetails(allocator, 888);
    try testing.expect(cold_details != null);
    var details = cold_details.?;
    defer details.deinit();
    try testing.expectEqualStrings("Christopher Nolan was born in London...", details.value.biography.?);

    // 3. getPeopleNeedingRefresh MUST NOT return Nolan! (He was migrated, not unfetched!)
    const needing = try storage.getPeopleNeedingRefresh(allocator, 30 * 86400);
    defer {
        for (needing) |*item| {
            var mut_item = item.*;
            mut_item.deinit(allocator);
        }
        allocator.free(needing);
    }
    try testing.expectEqual(@as(usize, 0), needing.len);
}

test "ShowCredit: storage CRUD, sorting, snapshot roundtrip, and getShowsByPerson" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_show_credits.json";
    const wal_path = "tmp/test_show_credits.wal";
    const persons_dir = "tmp/test_show_credits_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("TV Shows", "/path/to/shows", .Shows);
    const show_id = try storage.addOrUpdateShow(.{
        .id = 0,
        .library_id = lib.id,
        .path = "/path/to/shows/Breaking Bad",
        .title = "Breaking Bad",
        .tmdb_id = 1396,
        .is_present = true,
        .credits_fetched = false,
    });

    // Verify getShowsMissingCredits finds the show
    {
        const missing = try storage.getShowsMissingCredits(allocator);
        defer {
            for (missing) |*s| {
                var mut = s.*;
                mut.deinit(allocator);
            }
            allocator.free(missing);
        }
        try testing.expectEqual(@as(usize, 1), missing.len);
        try testing.expectEqual(show_id, missing[0].id);
    }

    // Add cast and crew
    _ = try storage.addShowCredit(.{
        .id = 0,
        .show_id = show_id,
        .person_id = 17419,
        .name = "Bryan Cranston",
        .character = "Walter White",
        .order = 0,
        .is_cast = true,
    });
    _ = try storage.addShowCredit(.{
        .id = 0,
        .show_id = show_id,
        .person_id = 84497,
        .name = "Aaron Paul",
        .character = "Jesse Pinkman",
        .order = 1,
        .is_cast = true,
    });
    _ = try storage.addShowCredit(.{
        .id = 0,
        .show_id = show_id,
        .person_id = 66633,
        .name = "Vince Gilligan",
        .job = "Creator",
        .department = "Writing",
        .order = 0,
        .is_cast = false,
    });

    storage.markShowCreditsFetched(show_id);
    try testing.expect(storage.hasShowCredits(show_id));

    // Show should no longer be missing credits
    {
        const missing = try storage.getShowsMissingCredits(allocator);
        defer {
            for (missing) |*s| {
                var mut = s.*;
                mut.deinit(allocator);
            }
            allocator.free(missing);
        }
        try testing.expectEqual(@as(usize, 0), missing.len);
    }

    // Verify retrieved credits are ordered: cast by order, then crew
    {
        const credits = try storage.getCreditsByShow(allocator, show_id);
        defer {
            for (credits) |*c| {
                var mut = c.*;
                mut.deinit(allocator);
            }
            allocator.free(credits);
        }
        try testing.expectEqual(@as(usize, 3), credits.len);
        try testing.expectEqualStrings("Bryan Cranston", credits[0].name);
        try testing.expectEqualStrings("Walter White", credits[0].character.?);
        try testing.expect(credits[0].is_cast);

        try testing.expectEqualStrings("Aaron Paul", credits[1].name);
        try testing.expectEqualStrings("Jesse Pinkman", credits[1].character.?);
        try testing.expect(credits[1].is_cast);

        try testing.expectEqualStrings("Vince Gilligan", credits[2].name);
        try testing.expectEqualStrings("Creator", credits[2].job.?);
        try testing.expect(!credits[2].is_cast);
    }

    // Verify getShowsByPerson
    {
        const cranston_shows = try storage.getShowsByPerson(allocator, 17419);
        defer {
            for (cranston_shows) |*s| {
                var mut = s.*;
                mut.deinit(allocator);
            }
            allocator.free(cranston_shows);
        }
        try testing.expectEqual(@as(usize, 1), cranston_shows.len);
        try testing.expectEqualStrings("Breaking Bad", cranston_shows[0].title);
    }

    // Snapshot save and restore
    try storage.snapshot();

    var storage2 = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage2.deinit();

    const loaded = try storage2.load();
    try testing.expect(loaded);

    const reloaded_credits = try storage2.getCreditsByShow(allocator, show_id);
    defer {
        for (reloaded_credits) |*c| {
            var mut = c.*;
            mut.deinit(allocator);
        }
        allocator.free(reloaded_credits);
    }
    try testing.expectEqual(@as(usize, 3), reloaded_credits.len);
    try testing.expectEqualStrings("Bryan Cranston", reloaded_credits[0].name);
    try testing.expectEqualStrings("Aaron Paul", reloaded_credits[1].name);
    try testing.expectEqualStrings("Vince Gilligan", reloaded_credits[2].name);
}

test "ShowCredit: re-linking show with different tmdb_id clears old credits and resets credits_fetched" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_show_relink.json";
    const wal_path = "tmp/test_show_relink.wal";
    const persons_dir = "tmp/test_show_relink_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("TV Shows", "/path/to/shows", .Shows);
    const show_id = try storage.addOrUpdateShow(.{
        .id = 0,
        .library_id = lib.id,
        .path = "/path/to/shows/Misidentified Show",
        .title = "Wrong Show Title",
        .tmdb_id = 99999,
        .is_present = true,
        .credits_fetched = true,
    });

    _ = try storage.addShowCredit(.{
        .id = 0,
        .show_id = show_id,
        .person_id = 111,
        .name = "Wrong Actor",
        .character = "Wrong Character",
        .order = 0,
        .is_cast = true,
    });

    try testing.expect(storage.hasShowCredits(show_id));

    // Re-link with new TMDB ID
    try storage.linkShowMetadata(
        show_id,
        1396,
        "Breaking Bad",
        "A chemistry teacher diagnosed with lung cancer...",
        "/poster.jpg",
        "/backdrop.jpg",
    );

    // Verify credits are cleared and credits_fetched is reset
    try testing.expect(!storage.hasShowCredits(show_id));

    const missing = try storage.getShowsMissingCredits(allocator);
    defer {
        for (missing) |*s| {
            var mut = s.*;
            mut.deinit(allocator);
        }
        allocator.free(missing);
    }
    try testing.expectEqual(@as(usize, 1), missing.len);
    try testing.expectEqual(show_id, missing[0].id);
    try testing.expect(!missing[0].credits_fetched);
    try testing.expectEqual(@as(i64, 1396), missing[0].tmdb_id.?);
}

test "ShowCredit: show with 0 credits and credits_fetched=true is not returned as missing" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_show_zero_credits.json";
    const wal_path = "tmp/test_show_zero_credits.wal";
    const persons_dir = "tmp/test_show_zero_credits_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("Shows", "/path/to/shows", .Shows);
    const show_id = try storage.addOrUpdateShow(.{
        .id = 0,
        .library_id = lib.id,
        .path = "/path/to/shows/Obscure Show",
        .title = "Obscure Show",
        .tmdb_id = 999999,
        .is_present = true,
        .credits_fetched = false,
    });

    // Before marking fetched: show is missing credits
    {
        const missing = try storage.getShowsMissingCredits(allocator);
        defer {
            for (missing) |*s| {
                var mut = s.*;
                mut.deinit(allocator);
            }
            allocator.free(missing);
        }
        try testing.expectEqual(@as(usize, 1), missing.len);
        try testing.expectEqual(show_id, missing[0].id);
    }

    // Mark show credits as fetched (even with 0 credits added, e.g. TMDB has no credits)
    storage.markShowCreditsFetched(show_id);
    try testing.expect(!storage.hasShowCredits(show_id));

    // Show must NOT be reported as missing credits anymore
    {
        const missing = try storage.getShowsMissingCredits(allocator);
        defer {
            for (missing) |*s| {
                var mut = s.*;
                mut.deinit(allocator);
            }
            allocator.free(missing);
        }
        try testing.expectEqual(@as(usize, 0), missing.len);
    }
}

test "SratimStorage: getCreditsByPerson and getMoviePeopleNamesMap exclude absent/deleted movies" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_absent_credits.json";
    const wal_path = "tmp/test_absent_credits.wal";
    const persons_dir = "tmp/test_absent_credits_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    // Add person
    try storage.addOrUpdatePerson(.{
        .id = 100,
        .name = "Keanu Reeves",
        .profile_path = null,
        .known_for_department = "Acting",
        .details_fetched = false,
        .details_updated_at = 0,
    });

    // Add movie 1 (present)
    const mov1_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = 1,
        .file_path = "/movies/matrix.mkv",
        .clean_name = "The Matrix",
        .title = "The Matrix",
        .tmdb_id = 603,
        .is_present = true,
    });

    // Add movie 2 (absent / deleted)
    const mov2_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = 1,
        .file_path = "/movies/john_wick.mkv",
        .clean_name = "John Wick",
        .title = "John Wick",
        .tmdb_id = 245891,
        .is_present = false,
    });

    // Add credits for both movies
    _ = try storage.addMovieCredit(.{
        .id = 0,
        .movie_id = mov1_id,
        .person_id = 100,
        .name = "Keanu Reeves",
        .character = "Neo",
        .profile_path = null,
        .order = 0,
        .is_cast = true,
    });

    _ = try storage.addMovieCredit(.{
        .id = 0,
        .movie_id = mov2_id,
        .person_id = 100,
        .name = "Keanu Reeves",
        .character = "John Wick",
        .profile_path = null,
        .order = 0,
        .is_cast = true,
    });

    // 1. getCreditsByPerson must only return credit for mov1 (present), not mov2 (absent)
    {
        const credits = try storage.getCreditsByPerson(allocator, 100);
        defer {
            for (credits) |*c| c.deinit(allocator);
            allocator.free(credits);
        }
        try testing.expectEqual(@as(usize, 1), credits.len);
        try testing.expectEqual(mov1_id, credits[0].movie_id);
    }

    // 2. getMoviesByPerson must only return mov1
    {
        const movies = try storage.getMoviesByPerson(allocator, 100);
        defer {
            for (movies) |*m| m.deinit(allocator);
            allocator.free(movies);
        }
        try testing.expectEqual(@as(usize, 1), movies.len);
        try testing.expectEqual(mov1_id, movies[0].id);
    }

    // 3. getMoviePeopleNamesMap must contain mov1 and NOT mov2
    {
        var people_map = try storage.getMoviePeopleNamesMap(allocator);
        defer {
            var it = people_map.iterator();
            while (it.next()) |e| allocator.free(e.value_ptr.*);
            people_map.deinit();
        }
        try testing.expect(people_map.contains(mov1_id));
        try testing.expect(!people_map.contains(mov2_id));
    }

    // 4. If mov1 is also marked absent, getCreditsByPerson returns 0
    storage.markAllMoviesAbsent(1);
    {
        const credits = try storage.getCreditsByPerson(allocator, 100);
        defer {
            for (credits) |*c| c.deinit(allocator);
            allocator.free(credits);
        }
        try testing.expectEqual(@as(usize, 0), credits.len);
    }
}

test "SratimStorage: getMoviesByLibrary sorts titles ignoring leading articles (A, An, The) and case" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_sort_movies.json";
    const wal_path = "tmp/test_sort_movies.wal";
    const persons_dir = "tmp/test_sort_movies_persons";
    defer {
        std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
        std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
        std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};
    }

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("Movies", "/movies", .Movies);

    const test_titles = [_][]const u8{
        "The Dark Knight",
        "Die Hard",
        "A Beautiful Mind",
        "Batman",
        "Alien",
        "An Inconvenient Truth",
    };

    for (test_titles, 1..) |title, i| {
        _ = try storage.addOrUpdateMovie(.{
            .id = @intCast(i),
            .library_id = lib.id,
            .file_path = title,
            .clean_name = title,
            .title = title,
            .is_present = true,
        });
    }

    const movies = try storage.getMoviesByLibrary(allocator, lib.id);
    defer {
        for (movies) |*m| m.deinit(allocator);
        allocator.free(movies);
    }

    try testing.expectEqual(@as(usize, 6), movies.len);

    const expected_order = [_][]const u8{
        "Alien",
        "Batman",
        "A Beautiful Mind",
        "The Dark Knight",
        "Die Hard",
        "An Inconvenient Truth",
    };

    for (movies, expected_order) |m, expected| {
        try testing.expectEqualStrings(expected, m.title.?);
    }
}

test "storage: deleteLibrary cascades removal of movies, shows, episodes, and credits" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_delete_lib_cascade.json";
    const wal_path = "tmp/test_delete_lib_cascade.wal";
    const persons_dir = "tmp/test_delete_lib_cascade_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    // 1. Create a movie library with a movie and credit
    const mov_lib = try storage.addLibrary("Action Movies", "/path/to/movies", .Movies);
    const movie_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = mov_lib.id,
        .file_path = "/path/to/movies/Movie.mkv",
        .clean_name = "Movie",
        .title = "Action Movie",
        .is_present = true,
    });
    _ = try storage.addMovieCredit(.{
        .id = 0,
        .movie_id = movie_id,
        .person_id = 100,
        .name = "Actor One",
        .is_cast = true,
    });

    // 2. Create a shows library with a show, episode, and credit
    const show_lib = try storage.addLibrary("TV Shows", "/path/to/shows", .Shows);
    const show_id = try storage.addOrUpdateShow(.{
        .id = 0,
        .library_id = show_lib.id,
        .path = "/path/to/shows/Show",
        .title = "Action Show",
        .is_present = true,
    });
    _ = try storage.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = show_id,
        .file_path = "/path/to/shows/Show/S01E01.mkv",
        .season = 1,
        .episode = 1,
        .is_present = true,
    });
    _ = try storage.addShowCredit(.{
        .id = 0,
        .show_id = show_id,
        .person_id = 200,
        .name = "Actor Two",
        .is_cast = true,
    });

    try testing.expectEqual(@as(usize, 2), storage.countLibraries());
    try testing.expectEqual(@as(usize, 1), storage.countMovies());
    try testing.expectEqual(@as(usize, 1), storage.countShows());
    try testing.expectEqual(@as(usize, 1), storage.countEpisodes());

    // Delete movie library
    try storage.deleteLibrary(mov_lib.id);

    try testing.expectEqual(@as(usize, 1), storage.countLibraries());
    try testing.expectEqual(@as(usize, 0), storage.countMovies());
    try testing.expectEqual(@as(usize, 1), storage.countShows());
    try testing.expectEqual(@as(usize, 1), storage.countEpisodes());

    // Verify calling deleteLibrary on already deleted library returns error.LibraryNotFound
    try testing.expectError(error.LibraryNotFound, storage.deleteLibrary(mov_lib.id));

    // Delete shows library
    try storage.deleteLibrary(show_lib.id);

    try testing.expectEqual(@as(usize, 0), storage.countLibraries());
    try testing.expectEqual(@as(usize, 0), storage.countShows());
    try testing.expectEqual(@as(usize, 0), storage.countEpisodes());
}

test "storage: movie and episode media probe cache persists across snapshot and invalidates on file_size change" {
    const testing = std.testing;
    const allocator = testing.allocator;

    std.Io.Dir.cwd().createDirPath(testing.io, "tmp") catch {};
    const snap_path = "tmp/test_probe_cache.json";
    const wal_path = "tmp/test_probe_cache.wal";
    const persons_dir = "tmp/test_probe_cache_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    {
        var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
        defer storage.deinit();

        const mov_lib = try storage.addLibrary("Movies", "/movies", .Movies);
        const movie_id = try storage.addOrUpdateMovie(.{
            .id = 0,
            .library_id = mov_lib.id,
            .file_path = "Inception.mkv",
            .clean_name = "Inception",
            .is_present = true,
            .file_size = 8_000_000_000,
        });

        const show_lib = try storage.addLibrary("Shows", "/shows", .Shows);
        const show_id = try storage.addOrUpdateShow(.{
            .id = 0,
            .library_id = show_lib.id,
            .path = "Greys Anatomy",
            .title = "Grey's Anatomy",
            .is_present = true,
        });
        const ep_id = try storage.addOrUpdateEpisode(.{
            .id = 0,
            .show_id = show_id,
            .file_path = "Greys Anatomy/Season 14/S14E05.mkv",
            .season = 14,
            .episode = 5,
            .is_present = true,
            .file_size = 1_500_000_000,
        });

        try storage.cacheMovieMediaInfo(movie_id, 8_000_000_000, 8880.5, "[{\"id\":1,\"label\":\"English\",\"codec\":\"DTS\"}]");
        try storage.cacheEpisodeMediaInfo(ep_id, 1_500_000_000, 2584.42, "[{\"id\":1,\"label\":\"English\",\"codec\":\"E-AC-3\"}]");
        try storage.snapshot();
    }

    // Reload from snapshot and verify probe cache survived and invalidates only when file_size changes
    var restored = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer restored.deinit();
    try testing.expect(try restored.load());

    {
        var mov = (try restored.getMovieById(allocator, 1)).?;
        defer mov.deinit(allocator);
        try testing.expectApproxEqAbs(@as(f64, 8880.5), mov.duration_sec, 0.01);
        try testing.expectEqualStrings("[{\"id\":1,\"label\":\"English\",\"codec\":\"DTS\"}]", mov.audio_tracks_json.?);

        var ep = (try restored.getEpisodeById(allocator, 1)).?;
        defer ep.deinit(allocator);
        try testing.expectApproxEqAbs(@as(f64, 2584.42), ep.duration_sec, 0.01);
        try testing.expectEqualStrings("[{\"id\":1,\"label\":\"English\",\"codec\":\"E-AC-3\"}]", ep.audio_tracks_json.?);
    }

    // Rescan with identical file_size preserves cache
    _ = try restored.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = 1,
        .file_path = "Greys Anatomy/Season 14/S14E05.mkv",
        .season = 14,
        .episode = 5,
        .is_present = true,
        .file_size = 1_500_000_000,
    });
    {
        var ep_same = (try restored.getEpisodeById(allocator, 1)).?;
        defer ep_same.deinit(allocator);
        try testing.expectApproxEqAbs(@as(f64, 2584.42), ep_same.duration_sec, 0.01);
        try testing.expect(ep_same.audio_tracks_json != null);
    }

    // Rescan with changed file_size invalidates cached duration_sec and audio_tracks_json
    _ = try restored.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = 1,
        .file_path = "Greys Anatomy/Season 14/S14E05.mkv",
        .season = 14,
        .episode = 5,
        .is_present = true,
        .file_size = 1_900_000_000,
    });
    {
        var ep_changed = (try restored.getEpisodeById(allocator, 1)).?;
        defer ep_changed.deinit(allocator);
        try testing.expectEqual(@as(f64, 0.0), ep_changed.duration_sec);
        try testing.expect(ep_changed.audio_tracks_json == null);
    }

    _ = try restored.addOrUpdateMovie(.{
        .id = 0,
        .library_id = 1,
        .file_path = "Inception.mkv",
        .clean_name = "Inception",
        .is_present = true,
        .file_size = 9_000_000_000,
    });
    {
        var mov_changed = (try restored.getMovieById(allocator, 1)).?;
        defer mov_changed.deinit(allocator);
        try testing.expectEqual(@as(f64, 0.0), mov_changed.duration_sec);
        try testing.expect(mov_changed.audio_tracks_json == null);
    }
}

test "STOR-03: Corrupt snapshot refuses to overwrite existing files in SratimStorage and LogsStorage" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const cat_snap = "tmp/test_stor03_cat.json";
    const cat_wal = "tmp/test_stor03_cat.wal";
    const cat_persons = "tmp/test_stor03_persons";
    const logs_snap = "tmp/test_stor03_logs.json";
    const logs_wal = "tmp/test_stor03_logs.wal";

    defer std.Io.Dir.cwd().deleteFile(testing.io, cat_snap) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, cat_wal) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, cat_persons) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, logs_snap) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, logs_wal) catch {};

    const corrupt_payload = "{corrupt json";
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = cat_snap, .data = corrupt_payload });
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = logs_snap, .data = corrupt_payload });

    // SratimStorage: load fails, sets snapshot_load_failed, and snapshot() refuses to overwrite
    {
        var storage = engine.SratimStorage.init(allocator, testing.io, cat_snap, cat_wal, cat_persons);
        defer storage.deinit();

        try testing.expectError(error.SyntaxError, storage.load());
        try testing.expect(storage.snapshot_load_failed);
        try testing.expectError(error.SnapshotLoadFailed, storage.snapshot());

        const on_disk = try std.Io.Dir.cwd().readFileAlloc(testing.io, cat_snap, allocator, std.Io.Limit.limited(4096));
        defer allocator.free(on_disk);
        try testing.expectEqualStrings(corrupt_payload, on_disk);
    }

    // LogsStorage: load sets snapshot_load_failed, and snapshot() refuses to overwrite
    {
        var logs = logs_engine.LogsStorage.init(allocator, testing.io, logs_snap, logs_wal);
        defer logs.deinit();

        _ = try logs.load();
        try testing.expect(logs.snapshot_load_failed);
        try testing.expectError(error.SnapshotLoadFailed, logs.snapshot());

        const on_disk = try std.Io.Dir.cwd().readFileAlloc(testing.io, logs_snap, allocator, std.Io.Limit.limited(4096));
        defer allocator.free(on_disk);
        try testing.expectEqualStrings(corrupt_payload, on_disk);
    }
}

test "STOR-04: Concurrent SratimStorage snapshots serialize cleanly without racing" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap_path = "tmp/test_stor04_concurrent.json";
    const wal_path = "tmp/test_stor04_concurrent.wal";
    const persons_dir = "tmp/test_stor04_persons";

    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const lib = try storage.addLibrary("Movies", "/tmp/movies", .Movies);
    _ = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib.id,
        .file_path = "Test.mkv",
        .clean_name = "Test",
        .is_present = true,
    });

    const Worker = struct {
        fn run(s: *engine.SratimStorage, failed: *std.atomic.Value(bool)) void {
            var i: usize = 0;
            while (i < 5) : (i += 1) {
                s.snapshot() catch {
                    failed.store(true, .release);
                    return;
                };
            }
        }
    };

    var failed = std.atomic.Value(bool).init(false);
    var threads: [4]std.Thread = undefined;
    for (&threads) |*th| {
        th.* = try std.Thread.spawn(.{}, Worker.run, .{ &storage, &failed });
    }
    for (threads) |th| th.join();

    try testing.expect(!failed.load(.acquire));

    var restored = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer restored.deinit();
    try testing.expect(try restored.load());
    try testing.expectEqual(@as(usize, 1), restored.countMovies());
}

test "SratimStorage: getRecentlyAdded interleaves movies and smart-groups TV shows" {
    const testing = std.testing;
    const allocator = testing.allocator;
    try std.Io.Dir.cwd().createDirPath(testing.io, "tmp");

    const snap_path = "tmp/test_recent_added.json";
    const wal_path = "tmp/test_recent_added.wal";
    const persons_dir = "tmp/test_recent_added_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons_dir) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap_path, wal_path, persons_dir);
    defer storage.deinit();

    const mov_lib = try storage.addLibrary("Movies", "/movies", .Movies);
    const show_lib = try storage.addLibrary("TV Shows", "/shows", .Shows);
    const other_lib = try storage.addLibrary("Personal", "/other", .Other);

    // 1. Movie added at t = 150_000
    _ = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = mov_lib.id,
        .file_path = "/movies/Arrival.mkv",
        .clean_name = "Arrival",
        .title = "Arrival",
        .release_date = "2016-11-11",
        .added_at = 150_000,
    });
    // .Other library movie should NOT appear in Recently Added
    _ = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = other_lib.id,
        .file_path = "/other/clip.mp4",
        .clean_name = "Clip",
        .added_at = 999_999,
    });

    // 2. Show A: single new episode added at t = 300_000 (after older S1 episode >24h earlier at t = 100_000) -> "S2 E06"
    const show_a = try storage.addOrUpdateShow(.{ .id = 0, .library_id = show_lib.id, .path = "/shows/Severance", .title = "Severance" });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_a, .file_path = "/shows/Severance/S01E01.mkv", .season = 1, .episode = 1, .added_at = 100_000 });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_a, .file_path = "/shows/Severance/S02E06.mkv", .season = 2, .episode = 6, .added_at = 300_000 });

    // 3. Show B: full season drop (3 episodes of Season 2 within 24h around t = 250_000) -> "Season 2"
    const show_b = try storage.addOrUpdateShow(.{ .id = 0, .library_id = show_lib.id, .path = "/shows/Andor", .title = "Andor" });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_b, .file_path = "/shows/Andor/S02E01.mkv", .season = 2, .episode = 1, .added_at = 249_990 });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_b, .file_path = "/shows/Andor/S02E02.mkv", .season = 2, .episode = 2, .added_at = 249_995 });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_b, .file_path = "/shows/Andor/S02E03.mkv", .season = 2, .episode = 3, .added_at = 250_000 });

    // 4. Show C: multi-season drop (S1 + S2 added together at t = 200_000) -> "2 Seasons"
    const show_c = try storage.addOrUpdateShow(.{ .id = 0, .library_id = show_lib.id, .path = "/shows/Dark", .title = "Dark" });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_c, .file_path = "/shows/Dark/S01E01.mkv", .season = 1, .episode = 1, .added_at = 199_995 });
    _ = try storage.addOrUpdateEpisode(.{ .id = 0, .show_id = show_c, .file_path = "/shows/Dark/S02E01.mkv", .season = 2, .episode = 1, .added_at = 200_000 });

    const recent = try storage.getRecentlyAdded(allocator, 10);
    defer {
        for (recent) |*r| {
            var mut = r.*;
            mut.deinit(allocator);
        }
        allocator.free(recent);
    }

    try testing.expectEqual(@as(usize, 4), recent.len);
    try testing.expectEqualStrings("Severance", recent[0].title);
    try testing.expectEqualStrings("S2 E06", recent[0].badge);
    try testing.expectEqualStrings("Andor", recent[1].title);
    try testing.expectEqualStrings("Season 2", recent[1].badge);
    try testing.expectEqualStrings("Dark", recent[2].title);
    try testing.expectEqualStrings("2 Seasons", recent[2].badge);
    try testing.expectEqualStrings("Arrival", recent[3].title);
    try testing.expectEqualStrings("2016", recent[3].badge);

    var lib_stats = try storage.getLibraryStatsMap(allocator);
    defer lib_stats.deinit();
    const mov_st = lib_stats.get(mov_lib.id).?;
    try testing.expectEqual(@as(usize, 1), mov_st.movies);
    const show_st = lib_stats.get(show_lib.id).?;
    try testing.expectEqual(@as(usize, 3), show_st.shows);
    try testing.expectEqual(@as(usize, 5), show_st.seasons); // Severance S1+S2, Andor S2, Dark S1+S2
    try testing.expectEqual(@as(usize, 7), show_st.episodes);
    const other_st = lib_stats.get(other_lib.id).?;
    try testing.expectEqual(@as(usize, 1), other_st.movies);
}

test "findNextEpisodeInSlice handles gaps, cross-season transitions, finale, and Specials" {
    const testing = std.testing;
    const media_mod = @import("media.zig");

    const episodes = [_]schema.Episode{
        .{ .id = 1, .show_id = 1, .file_path = "s00e01.mkv", .season = 0, .episode = 1, .is_present = true },
        .{ .id = 2, .show_id = 1, .file_path = "s00e02.mkv", .season = 0, .episode = 2, .is_present = true },
        .{ .id = 10, .show_id = 1, .file_path = "s01e01.mkv", .season = 1, .episode = 1, .is_present = true },
        .{ .id = 11, .show_id = 1, .file_path = "s01e02.mkv", .season = 1, .episode = 2, .is_present = false },
        .{ .id = 12, .show_id = 1, .file_path = "s01e03.mkv", .season = 1, .episode = 3, .is_present = true },
        .{ .id = 20, .show_id = 1, .file_path = "s02e01.mkv", .season = 2, .episode = 1, .is_present = false },
        .{ .id = 21, .show_id = 1, .file_path = "s02e02.mkv", .season = 2, .episode = 2, .is_present = true },
    };

    // Specials advance within Specials, never jumping into Season 1
    try testing.expectEqual(@as(i64, 2), media_mod.findNextEpisodeInSlice(&episodes, 1).?.id);
    try testing.expect(media_mod.findNextEpisodeInSlice(&episodes, 2) == null);

    // Same-season skips absent episode (gap S01E01 -> S01E03)
    try testing.expectEqual(@as(i64, 12), media_mod.findNextEpisodeInSlice(&episodes, 10).?.id);

    // Cross-season skips absent S02E01 -> lands on S02E02
    try testing.expectEqual(@as(i64, 21), media_mod.findNextEpisodeInSlice(&episodes, 12).?.id);

    // Series finale returns null
    try testing.expect(media_mod.findNextEpisodeInSlice(&episodes, 21) == null);

    // Unknown episode id returns null
    try testing.expect(media_mod.findNextEpisodeInSlice(&episodes, 999) == null);
}

test "SratimStorage.getNextEpisode sorts deterministically and returns cloned next episode" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const snap = "tmp/test_next_ep.json";
    const wal = "tmp/test_next_ep.wal";
    const persons = "tmp/test_next_ep_persons";
    defer std.Io.Dir.cwd().deleteFile(testing.io, snap) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, wal) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, persons) catch {};

    var storage = engine.SratimStorage.init(allocator, testing.io, snap, wal, persons);
    defer storage.deinit();

    const show_id = try storage.addOrUpdateShow(.{
        .id = 0,
        .library_id = 1,
        .path = "shows/next_test",
        .title = "Next Test",
        .is_present = true,
    });

    const ep_s2e1 = try storage.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = show_id,
        .file_path = "s02e01.mkv",
        .season = 2,
        .episode = 1,
        .title = "Season Two Premiere",
        .is_present = true,
    });
    const ep_s1e2 = try storage.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = show_id,
        .file_path = "s01e02.mkv",
        .season = 1,
        .episode = 2,
        .title = "Finale",
        .is_present = true,
    });
    const ep_s0e1 = try storage.addOrUpdateEpisode(.{
        .id = 0,
        .show_id = show_id,
        .file_path = "s00e01.mkv",
        .season = 0,
        .episode = 1,
        .title = "Pilot Special",
        .is_present = true,
    });

    {
        var next = (try storage.getNextEpisode(allocator, show_id, ep_s1e2)).?;
        defer next.deinit(allocator);
        try testing.expectEqual(ep_s2e1, next.id);
        try testing.expectEqualStrings("Season Two Premiere", next.title.?);
    }

    // Specials do not jump into regular seasons
    try testing.expect((try storage.getNextEpisode(allocator, show_id, ep_s0e1)) == null);
    // Series finale returns null
    try testing.expect((try storage.getNextEpisode(allocator, show_id, ep_s2e1)) == null);
}



