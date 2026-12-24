const std = @import("std");

pub const LibraryType = enum {
    Movies,
    Shows,
    Other,

    pub fn toString(self: LibraryType) []const u8 {
        return switch (self) {
            .Movies => "Movies",
            .Shows => "Shows",
            .Other => "Other",
        };
    }

    pub fn fromString(str: []const u8) ?LibraryType {
        if (std.mem.eql(u8, str, "Movies")) return .Movies;
        if (std.mem.eql(u8, str, "Shows")) return .Shows;
        if (std.mem.eql(u8, str, "Other")) return .Other;
        return null;
    }
};

pub const Library = struct {
    id: i64,
    name: []const u8,
    path: []const u8,
    lib_type: LibraryType = .Other,
    is_enabled: bool = true,
    depth_limit: i32 = -1,
    scan_interval: i32 = 0,
    metadata_language: []const u8 = "en",
    ignore_patterns: ?[]const u8 = null,
    include_in_dashboard: bool = true,
    created_at: i64 = 0,
    updated_at: i64 = 0,
    last_scanned_at: ?i64 = null,

    pub fn clone(self: Library, allocator: std.mem.Allocator) !Library {
        const name = try allocator.dupe(u8, self.name);
        errdefer allocator.free(name);
        const path = try allocator.dupe(u8, self.path);
        errdefer allocator.free(path);
        const metadata_language = try allocator.dupe(u8, self.metadata_language);
        errdefer allocator.free(metadata_language);
        const ignore_patterns = if (self.ignore_patterns) |p| try allocator.dupe(u8, p) else null;
        return .{
            .id = self.id,
            .name = name,
            .path = path,
            .lib_type = self.lib_type,
            .is_enabled = self.is_enabled,
            .depth_limit = self.depth_limit,
            .scan_interval = self.scan_interval,
            .metadata_language = metadata_language,
            .ignore_patterns = ignore_patterns,
            .include_in_dashboard = self.include_in_dashboard,
            .created_at = self.created_at,
            .updated_at = self.updated_at,
            .last_scanned_at = self.last_scanned_at,
        };
    }

    pub fn deinit(self: *Library, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        allocator.free(self.path);
        allocator.free(self.metadata_language);
        if (self.ignore_patterns) |p| allocator.free(p);
    }
};

pub const Movie = struct {
    id: i64,
    library_id: i64,
    file_path: []const u8,
    clean_name: []const u8,
    is_present: bool = true,
    tmdb_id: ?i64 = null,
    title: ?[]const u8 = null,
    overview: ?[]const u8 = null,
    poster_path: ?[]const u8 = null,
    backdrop_path: ?[]const u8 = null,
    release_date: ?[]const u8 = null,
    file_size: i64 = 0,
    credits_fetched: bool = false,
    duration_sec: f64 = 0.0,
    audio_tracks_json: ?[]const u8 = null,
    added_at: i64 = 0,
    has_thumb: bool = false,
    thumb_version: u8 = 0,

    pub fn clone(self: Movie, allocator: std.mem.Allocator) !Movie {
        const file_path = try allocator.dupe(u8, self.file_path);
        errdefer allocator.free(file_path);
        const clean_name = try allocator.dupe(u8, self.clean_name);
        errdefer allocator.free(clean_name);
        const title = if (self.title) |t| try allocator.dupe(u8, t) else null;
        errdefer if (title) |t| allocator.free(t);
        const overview = if (self.overview) |o| try allocator.dupe(u8, o) else null;
        errdefer if (overview) |o| allocator.free(o);
        const poster_path = if (self.poster_path) |p| try allocator.dupe(u8, p) else null;
        errdefer if (poster_path) |p| allocator.free(p);
        const backdrop_path = if (self.backdrop_path) |b| try allocator.dupe(u8, b) else null;
        errdefer if (backdrop_path) |b| allocator.free(b);
        const release_date = if (self.release_date) |r| try allocator.dupe(u8, r) else null;
        errdefer if (release_date) |r| allocator.free(r);
        const audio_tracks_json = if (self.audio_tracks_json) |atj| try allocator.dupe(u8, atj) else null;
        return .{
            .id = self.id,
            .library_id = self.library_id,
            .file_path = file_path,
            .clean_name = clean_name,
            .is_present = self.is_present,
            .tmdb_id = self.tmdb_id,
            .title = title,
            .overview = overview,
            .poster_path = poster_path,
            .backdrop_path = backdrop_path,
            .release_date = release_date,
            .file_size = self.file_size,
            .credits_fetched = self.credits_fetched,
            .duration_sec = self.duration_sec,
            .audio_tracks_json = audio_tracks_json,
            .added_at = self.added_at,
            .has_thumb = self.has_thumb,
            .thumb_version = self.thumb_version,
        };
    }

    pub fn deinit(self: *Movie, allocator: std.mem.Allocator) void {
        allocator.free(self.file_path);
        allocator.free(self.clean_name);
        if (self.title) |t| allocator.free(t);
        if (self.overview) |o| allocator.free(o);
        if (self.poster_path) |p| allocator.free(p);
        if (self.backdrop_path) |b| allocator.free(b);
        if (self.release_date) |r| allocator.free(r);
        if (self.audio_tracks_json) |atj| allocator.free(atj);
    }
};

pub const Show = struct {
    id: i64,
    library_id: i64,
    path: []const u8,
    title: []const u8,
    is_present: bool = true,
    tmdb_id: ?i64 = null,
    overview: ?[]const u8 = null,
    poster_path: ?[]const u8 = null,
    backdrop_path: ?[]const u8 = null,
    credits_fetched: bool = false,
    has_thumb: bool = false,
    thumb_version: u8 = 0,

    pub fn clone(self: Show, allocator: std.mem.Allocator) !Show {
        const path = try allocator.dupe(u8, self.path);
        errdefer allocator.free(path);
        const title = try allocator.dupe(u8, self.title);
        errdefer allocator.free(title);
        const overview = if (self.overview) |o| try allocator.dupe(u8, o) else null;
        errdefer if (overview) |o| allocator.free(o);
        const poster_path = if (self.poster_path) |p| try allocator.dupe(u8, p) else null;
        errdefer if (poster_path) |p| allocator.free(p);
        const backdrop_path = if (self.backdrop_path) |b| try allocator.dupe(u8, b) else null;
        return .{
            .id = self.id,
            .library_id = self.library_id,
            .path = path,
            .title = title,
            .is_present = self.is_present,
            .tmdb_id = self.tmdb_id,
            .overview = overview,
            .poster_path = poster_path,
            .backdrop_path = backdrop_path,
            .credits_fetched = self.credits_fetched,
            .has_thumb = self.has_thumb,
            .thumb_version = self.thumb_version,
        };
    }

    pub fn deinit(self: *Show, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.title);
        if (self.overview) |o| allocator.free(o);
        if (self.poster_path) |p| allocator.free(p);
        if (self.backdrop_path) |b| allocator.free(b);
    }
};

pub const Episode = struct {
    id: i64,
    show_id: i64,
    file_path: []const u8,
    season: i32 = 0,
    episode: i32 = 0,
    is_present: bool = true,
    tmdb_id: ?i64 = null,
    title: ?[]const u8 = null,
    overview: ?[]const u8 = null,
    still_path: ?[]const u8 = null,
    file_size: i64 = 0,
    duration_sec: f64 = 0.0,
    audio_tracks_json: ?[]const u8 = null,
    added_at: i64 = 0,
    has_thumb: bool = false,
    thumb_version: u8 = 0,

    pub fn clone(self: Episode, allocator: std.mem.Allocator) !Episode {
        const file_path = try allocator.dupe(u8, self.file_path);
        errdefer allocator.free(file_path);
        const title = if (self.title) |t| try allocator.dupe(u8, t) else null;
        errdefer if (title) |t| allocator.free(t);
        const overview = if (self.overview) |o| try allocator.dupe(u8, o) else null;
        errdefer if (overview) |o| allocator.free(o);
        const still_path = if (self.still_path) |s| try allocator.dupe(u8, s) else null;
        errdefer if (still_path) |s| allocator.free(s);
        const audio_tracks_json = if (self.audio_tracks_json) |atj| try allocator.dupe(u8, atj) else null;
        return .{
            .id = self.id,
            .show_id = self.show_id,
            .file_path = file_path,
            .season = self.season,
            .episode = self.episode,
            .is_present = self.is_present,
            .tmdb_id = self.tmdb_id,
            .title = title,
            .overview = overview,
            .still_path = still_path,
            .file_size = self.file_size,
            .duration_sec = self.duration_sec,
            .audio_tracks_json = audio_tracks_json,
            .added_at = self.added_at,
            .has_thumb = self.has_thumb,
            .thumb_version = self.thumb_version,
        };
    }

    pub fn deinit(self: *Episode, allocator: std.mem.Allocator) void {
        allocator.free(self.file_path);
        if (self.title) |t| allocator.free(t);
        if (self.overview) |o| allocator.free(o);
        if (self.still_path) |s| allocator.free(s);
        if (self.audio_tracks_json) |atj| allocator.free(atj);
    }
};

pub const User = struct {
    id: i64,
    username: []const u8,
    password_hash: []const u8,
    salt: []const u8,
    is_admin: bool = false,

    pub fn clone(self: User, allocator: std.mem.Allocator) !User {
        const username = try allocator.dupe(u8, self.username);
        errdefer allocator.free(username);
        const password_hash = try allocator.dupe(u8, self.password_hash);
        errdefer allocator.free(password_hash);
        const salt = try allocator.dupe(u8, self.salt);
        return .{
            .id = self.id,
            .username = username,
            .password_hash = password_hash,
            .salt = salt,
            .is_admin = self.is_admin,
        };
    }

    pub fn deinit(self: *User, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
        allocator.free(self.password_hash);
        allocator.free(self.salt);
    }
};

pub const Session = struct {
    token: []const u8,
    username: []const u8,
    is_admin: bool = false,
    created_at: i64 = 0,
    expires_at: i64 = 0,

    pub fn clone(self: Session, allocator: std.mem.Allocator) !Session {
        const token = try allocator.dupe(u8, self.token);
        errdefer allocator.free(token);
        const username = try allocator.dupe(u8, self.username);
        return .{
            .token = token,
            .username = username,
            .is_admin = self.is_admin,
            .created_at = self.created_at,
            .expires_at = self.expires_at,
        };
    }

    pub fn deinit(self: *Session, allocator: std.mem.Allocator) void {
        allocator.free(self.token);
        allocator.free(self.username);
    }
};

pub const PlaybackProgress = struct {
    username: []const u8,
    movie_id: i64,
    position: f64,
    duration: f64,
    updated_at: i64,

    pub fn clone(self: PlaybackProgress, allocator: std.mem.Allocator) !PlaybackProgress {
        return .{
            .username = try allocator.dupe(u8, self.username),
            .movie_id = self.movie_id,
            .position = self.position,
            .duration = self.duration,
            .updated_at = self.updated_at,
        };
    }

    pub fn deinit(self: *PlaybackProgress, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
    }
};

pub const EpisodePlaybackProgress = struct {
    username: []const u8,
    episode_id: i64,
    position: f64,
    duration: f64,
    updated_at: i64,

    pub fn clone(self: EpisodePlaybackProgress, allocator: std.mem.Allocator) !EpisodePlaybackProgress {
        return .{
            .username = try allocator.dupe(u8, self.username),
            .episode_id = self.episode_id,
            .position = self.position,
            .duration = self.duration,
            .updated_at = self.updated_at,
        };
    }

    pub fn deinit(self: *EpisodePlaybackProgress, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
    }
};

pub const WatchMediaType = enum {
    movie,
    episode,
};

pub const WatchTimeBucket = struct {
    username: []const u8,
    media_type: WatchMediaType,
    item_id: i64,
    hour_epoch: i64,
    seconds_watched: u64 = 0,
    play_count: u64 = 0,
    last_timestamp: i64 = 0,

    pub fn clone(self: WatchTimeBucket, allocator: std.mem.Allocator) !WatchTimeBucket {
        return .{
            .username = try allocator.dupe(u8, self.username),
            .media_type = self.media_type,
            .item_id = self.item_id,
            .hour_epoch = self.hour_epoch,
            .seconds_watched = self.seconds_watched,
            .play_count = self.play_count,
            .last_timestamp = self.last_timestamp,
        };
    }

    pub fn deinit(self: *WatchTimeBucket, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
    }
};

pub const PlaybackLog = struct {
    id: i64,
    username: []const u8,
    movie_id: i64,
    event_type: []const u8,
    position: f64,
    timestamp: i64,

    pub fn clone(self: PlaybackLog, allocator: std.mem.Allocator) !PlaybackLog {
        const username = try allocator.dupe(u8, self.username);
        errdefer allocator.free(username);
        const event_type = try allocator.dupe(u8, self.event_type);
        return .{
            .id = self.id,
            .username = username,
            .movie_id = self.movie_id,
            .event_type = event_type,
            .position = self.position,
            .timestamp = self.timestamp,
        };
    }

    pub fn deinit(self: *PlaybackLog, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
        allocator.free(self.event_type);
    }
};

pub const EpisodePlaybackLog = struct {
    id: i64,
    username: []const u8,
    episode_id: i64,
    event_type: []const u8,
    position: f64,
    timestamp: i64,

    pub fn clone(self: EpisodePlaybackLog, allocator: std.mem.Allocator) !EpisodePlaybackLog {
        const username = try allocator.dupe(u8, self.username);
        errdefer allocator.free(username);
        const event_type = try allocator.dupe(u8, self.event_type);
        return .{
            .id = self.id,
            .username = username,
            .episode_id = self.episode_id,
            .event_type = event_type,
            .position = self.position,
            .timestamp = self.timestamp,
        };
    }

    pub fn deinit(self: *EpisodePlaybackLog, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
        allocator.free(self.event_type);
    }
};

pub const LoginLog = struct {
    id: i64,
    username: []const u8,
    status: []const u8,
    ip_address: []const u8,
    timestamp: i64,

    pub fn clone(self: LoginLog, allocator: std.mem.Allocator) !LoginLog {
        const username = try allocator.dupe(u8, self.username);
        errdefer allocator.free(username);
        const status = try allocator.dupe(u8, self.status);
        errdefer allocator.free(status);
        const ip_address = try allocator.dupe(u8, self.ip_address);
        return .{
            .id = self.id,
            .username = username,
            .status = status,
            .ip_address = ip_address,
            .timestamp = self.timestamp,
        };
    }

    pub fn deinit(self: *LoginLog, allocator: std.mem.Allocator) void {
        allocator.free(self.username);
        allocator.free(self.status);
        allocator.free(self.ip_address);
    }
};

pub const Person = struct {
    id: i64, // TMDB Person ID
    name: []const u8,
    profile_path: ?[]const u8 = null,
    known_for_department: ?[]const u8 = null,
    details_fetched: bool = false,
    details_updated_at: i64 = 0,

    pub fn clone(self: Person, allocator: std.mem.Allocator) !Person {
        const name = try allocator.dupe(u8, self.name);
        errdefer allocator.free(name);
        const profile_path = if (self.profile_path) |p| try allocator.dupe(u8, p) else null;
        errdefer if (profile_path) |p| allocator.free(p);
        const known_for_department = if (self.known_for_department) |d| try allocator.dupe(u8, d) else null;
        return .{
            .id = self.id,
            .name = name,
            .profile_path = profile_path,
            .known_for_department = known_for_department,
            .details_fetched = self.details_fetched,
            .details_updated_at = self.details_updated_at,
        };
    }

    pub fn deinit(self: *Person, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        if (self.profile_path) |p| allocator.free(p);
        if (self.known_for_department) |d| allocator.free(d);
    }
};

pub const PersonDetails = struct {
    biography: ?[]const u8 = null,
    birthday: ?[]const u8 = null,
    deathday: ?[]const u8 = null,
    place_of_birth: ?[]const u8 = null,
    imdb_id: ?[]const u8 = null,
    filmography_json: ?[]const u8 = null,

    pub fn clone(self: PersonDetails, allocator: std.mem.Allocator) !PersonDetails {
        const biography = if (self.biography) |b| try allocator.dupe(u8, b) else null;
        errdefer if (biography) |b| allocator.free(b);
        const birthday = if (self.birthday) |b| try allocator.dupe(u8, b) else null;
        errdefer if (birthday) |b| allocator.free(b);
        const deathday = if (self.deathday) |d| try allocator.dupe(u8, d) else null;
        errdefer if (deathday) |d| allocator.free(d);
        const place_of_birth = if (self.place_of_birth) |p| try allocator.dupe(u8, p) else null;
        errdefer if (place_of_birth) |p| allocator.free(p);
        const imdb_id = if (self.imdb_id) |i| try allocator.dupe(u8, i) else null;
        errdefer if (imdb_id) |i| allocator.free(i);
        const filmography_json = if (self.filmography_json) |f| try allocator.dupe(u8, f) else null;
        return .{
            .biography = biography,
            .birthday = birthday,
            .deathday = deathday,
            .place_of_birth = place_of_birth,
            .imdb_id = imdb_id,
            .filmography_json = filmography_json,
        };
    }

    pub fn deinit(self: *PersonDetails, allocator: std.mem.Allocator) void {
        if (self.biography) |b| allocator.free(b);
        if (self.birthday) |b| allocator.free(b);
        if (self.deathday) |d| allocator.free(d);
        if (self.place_of_birth) |p| allocator.free(p);
        if (self.imdb_id) |i| allocator.free(i);
        if (self.filmography_json) |f| allocator.free(f);
    }
};

pub const MovieCredit = struct {
    id: i64,
    movie_id: i64,
    person_id: i64,
    name: []const u8,
    character: ?[]const u8 = null,
    job: ?[]const u8 = null,
    department: []const u8 = "Acting",
    profile_path: ?[]const u8 = null,
    order: i32 = 0,
    is_cast: bool = true,

    pub fn clone(self: MovieCredit, allocator: std.mem.Allocator) !MovieCredit {
        const name = try allocator.dupe(u8, self.name);
        errdefer allocator.free(name);
        const character = if (self.character) |c| try allocator.dupe(u8, c) else null;
        errdefer if (character) |c| allocator.free(c);
        const job = if (self.job) |j| try allocator.dupe(u8, j) else null;
        errdefer if (job) |j| allocator.free(j);
        const department = try allocator.dupe(u8, self.department);
        errdefer allocator.free(department);
        const profile_path = if (self.profile_path) |p| try allocator.dupe(u8, p) else null;
        return .{
            .id = self.id,
            .movie_id = self.movie_id,
            .person_id = self.person_id,
            .name = name,
            .character = character,
            .job = job,
            .department = department,
            .profile_path = profile_path,
            .order = self.order,
            .is_cast = self.is_cast,
        };
    }

    pub fn deinit(self: *MovieCredit, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        if (self.character) |c| allocator.free(c);
        if (self.job) |j| allocator.free(j);
        allocator.free(self.department);
        if (self.profile_path) |p| allocator.free(p);
    }
};

pub const ShowCredit = struct {
    id: i64 = 0,
    show_id: i64,
    person_id: i64,
    name: []const u8,
    character: ?[]const u8 = null,
    job: ?[]const u8 = null,
    department: []const u8 = "Acting",
    profile_path: ?[]const u8 = null,
    order: i32 = 0,
    is_cast: bool = true,

    pub fn clone(self: ShowCredit, allocator: std.mem.Allocator) !ShowCredit {
        const name = try allocator.dupe(u8, self.name);
        errdefer allocator.free(name);
        const character = if (self.character) |c| try allocator.dupe(u8, c) else null;
        errdefer if (character) |c| allocator.free(c);
        const job = if (self.job) |j| try allocator.dupe(u8, j) else null;
        errdefer if (job) |j| allocator.free(j);
        const department = try allocator.dupe(u8, self.department);
        errdefer allocator.free(department);
        const profile_path = if (self.profile_path) |p| try allocator.dupe(u8, p) else null;
        return .{
            .id = self.id,
            .show_id = self.show_id,
            .person_id = self.person_id,
            .name = name,
            .character = character,
            .job = job,
            .department = department,
            .profile_path = profile_path,
            .order = self.order,
            .is_cast = self.is_cast,
        };
    }

    pub fn deinit(self: *ShowCredit, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        if (self.character) |c| allocator.free(c);
        if (self.job) |j| allocator.free(j);
        allocator.free(self.department);
        if (self.profile_path) |p| allocator.free(p);
    }
};
