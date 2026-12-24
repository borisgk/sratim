const std = @import("std");
const schema = @import("../schema.zig");
const engine = @import("../engine.zig");
const SratimStorage = engine.SratimStorage;

pub fn addLibrary(self: *SratimStorage, name: []const u8, path: []const u8, lib_type: schema.LibraryType) !schema.Library {
    self.writeLock();
    defer self.writeUnlock();

    const current_time = self.now();
    const id = self.next_library_id;
    self.next_library_id += 1;

    const lib = schema.Library{
        .id = id,
        .name = try self.allocator.dupe(u8, name),
        .path = try self.allocator.dupe(u8, path),
        .lib_type = lib_type,
        .is_enabled = true,
        .depth_limit = -1,
        .scan_interval = 0,
        .metadata_language = try self.allocator.dupe(u8, "en"),
        .ignore_patterns = null,
        .include_in_dashboard = true,
        .created_at = current_time,
        .updated_at = current_time,
        .last_scanned_at = null,
    };
    try self.libraries.put(id, lib);
    return lib;
}

pub fn getLibraries(self: *SratimStorage, allocator: std.mem.Allocator) ![]schema.Library {
    self.readLock();
    defer self.readUnlock();

    var list = std.ArrayList(schema.Library).empty;
    errdefer {
        for (list.items) |*l| l.deinit(allocator);
        list.deinit(allocator);
    }

    var it = self.libraries.iterator();
    while (it.next()) |e| {
        try list.append(allocator, try e.value_ptr.clone(allocator));
    }

    // Sort by type then name
    std.sort.pdq(schema.Library, list.items, {}, struct {
        fn lessThan(_: void, a: schema.Library, b: schema.Library) bool {
            const a_order: u8 = switch (a.lib_type) {
                .Movies => 1,
                .Shows => 2,
                .Other => 3,
            };
            const b_order: u8 = switch (b.lib_type) {
                .Movies => 1,
                .Shows => 2,
                .Other => 3,
            };
            if (a_order != b_order) return a_order < b_order;
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lessThan);

    return try list.toOwnedSlice(allocator);
}

pub fn getLibraryById(self: *SratimStorage, allocator: std.mem.Allocator, id: i64) !?schema.Library {
    self.readLock();
    defer self.readUnlock();

    if (self.libraries.get(id)) |lib| {
        return try lib.clone(allocator);
    }
    return null;
}

pub fn countLibraries(self: *SratimStorage) usize {
    self.readLock();
    defer self.readUnlock();
    return self.libraries.count();
}

pub fn updateLibraryScanTime(self: *SratimStorage, id: i64, timestamp: i64) void {
    self.writeLock();
    defer self.writeUnlock();
    if (self.libraries.getPtr(id)) |ptr| {
        ptr.last_scanned_at = timestamp;
        ptr.updated_at = timestamp;
    }
}

pub fn renameLibrary(self: *SratimStorage, id: i64, new_name: []const u8) !void {
    self.writeLock();
    defer self.writeUnlock();

    const trimmed = std.mem.trim(u8, new_name, " \t\r\n");
    if (trimmed.len == 0) return error.EmptyLibraryName;

    if (self.libraries.getPtr(id)) |ptr| {
        const old_name = ptr.name;
        ptr.name = try self.allocator.dupe(u8, trimmed);
        self.allocator.free(old_name);
        ptr.updated_at = self.now();
    } else {
        return error.LibraryNotFound;
    }
}

pub fn deleteLibrary(self: *SratimStorage, id: i64) !void {
    self.writeLock();
    defer self.writeUnlock();

    if (self.libraries.get(id) == null) {
        return error.LibraryNotFound;
    }

    // 1. Collect and delete movies in this library (and their credits)
    var movie_ids = std.ArrayList(i64).empty;
    defer movie_ids.deinit(self.allocator);

    var m_it = self.movies.iterator();
    while (m_it.next()) |e| {
        if (e.value_ptr.library_id == id) {
            try movie_ids.append(self.allocator, e.key_ptr.*);
        }
    }

    for (movie_ids.items) |movie_id| {
        var credit_ids = std.ArrayList(i64).empty;
        defer credit_ids.deinit(self.allocator);

        var c_it = self.movie_credits.iterator();
        while (c_it.next()) |ce| {
            if (ce.value_ptr.movie_id == movie_id) {
                try credit_ids.append(self.allocator, ce.key_ptr.*);
            }
        }

        for (credit_ids.items) |cid| {
            if (self.movie_credits.fetchRemove(cid)) |entry| {
                var c = entry.value;
                c.deinit(self.allocator);
            }
        }

        if (self.movies.fetchRemove(movie_id)) |entry| {
            var m = entry.value;
            m.deinit(self.allocator);
        }
    }

    // 2. Collect and delete shows in this library (and their episodes & credits)
    var show_ids = std.ArrayList(i64).empty;
    defer show_ids.deinit(self.allocator);

    var s_it = self.shows.iterator();
    while (s_it.next()) |e| {
        if (e.value_ptr.library_id == id) {
            try show_ids.append(self.allocator, e.key_ptr.*);
        }
    }

    for (show_ids.items) |show_id| {
        // Collect and delete episodes for this show
        var episode_ids = std.ArrayList(i64).empty;
        defer episode_ids.deinit(self.allocator);

        var ep_it = self.episodes.iterator();
        while (ep_it.next()) |ee| {
            if (ee.value_ptr.show_id == show_id) {
                try episode_ids.append(self.allocator, ee.key_ptr.*);
            }
        }

        for (episode_ids.items) |epid| {
            if (self.episodes.fetchRemove(epid)) |entry| {
                var ep = entry.value;
                ep.deinit(self.allocator);
            }
        }

        // Collect and delete credits for this show
        var credit_ids = std.ArrayList(i64).empty;
        defer credit_ids.deinit(self.allocator);

        var sc_it = self.show_credits.iterator();
        while (sc_it.next()) |ce| {
            if (ce.value_ptr.show_id == show_id) {
                try credit_ids.append(self.allocator, ce.key_ptr.*);
            }
        }

        for (credit_ids.items) |cid| {
            if (self.show_credits.fetchRemove(cid)) |entry| {
                var c = entry.value;
                c.deinit(self.allocator);
            }
        }

        if (self.shows.fetchRemove(show_id)) |entry| {
            var s = entry.value;
            s.deinit(self.allocator);
        }
    }

    // 3. Remove and deinit the library record itself
    if (self.libraries.fetchRemove(id)) |kv| {
        var val = kv.value;
        val.deinit(self.allocator);
    }
}

pub fn markAllMoviesAbsent(self: *SratimStorage, library_id: i64) void {
    self.writeLock();
    defer self.writeUnlock();
    var it = self.movies.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.library_id == library_id) {
            e.value_ptr.is_present = false;
        }
    }
}

pub fn markAllShowsAbsent(self: *SratimStorage, library_id: i64) void {
    self.writeLock();
    defer self.writeUnlock();
    var it = self.shows.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.library_id == library_id) {
            e.value_ptr.is_present = false;
            // Mark episodes absent
            var ep_it = self.episodes.iterator();
            while (ep_it.next()) |ep| {
                if (ep.value_ptr.show_id == e.key_ptr.*) {
                    ep.value_ptr.is_present = false;
                }
            }
        }
    }
}

pub const LibraryStats = struct {
    movies: usize = 0,
    shows: usize = 0,
    seasons: usize = 0,
    episodes: usize = 0,
};

/// Computes per-library present item counts (movies/assets, shows, distinct seasons, episodes) in one lock pass.
pub fn getLibraryStatsMap(self: *SratimStorage, allocator: std.mem.Allocator) !std.AutoHashMap(i64, LibraryStats) {
    self.readLock();
    defer self.readUnlock();

    var map = std.AutoHashMap(i64, LibraryStats).init(allocator);
    errdefer map.deinit();

    var m_it = self.movies.iterator();
    while (m_it.next()) |e| {
        if (!e.value_ptr.is_present) continue;
        const gop = try map.getOrPut(e.value_ptr.library_id);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        gop.value_ptr.movies += 1;
    }

    var sh_it = self.shows.iterator();
    while (sh_it.next()) |e| {
        if (!e.value_ptr.is_present) continue;
        const gop = try map.getOrPut(e.value_ptr.library_id);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        gop.value_ptr.shows += 1;
    }

    const SeasonKey = struct { show_id: i64, season: i32 };
    var seen_seasons = std.AutoHashMap(SeasonKey, void).init(allocator);
    defer seen_seasons.deinit();

    var ep_it = self.episodes.iterator();
    while (ep_it.next()) |e| {
        const ep = e.value_ptr;
        if (!ep.is_present) continue;
        const sh = self.shows.get(ep.show_id) orelse continue;
        if (!sh.is_present) continue;

        const gop = try map.getOrPut(sh.library_id);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        gop.value_ptr.episodes += 1;

        const sgop = try seen_seasons.getOrPut(.{ .show_id = ep.show_id, .season = ep.season });
        if (!sgop.found_existing) {
            gop.value_ptr.seasons += 1;
        }
    }

    return map;
}
