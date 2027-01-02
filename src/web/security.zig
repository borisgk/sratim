const std = @import("std");
const config_mod = @import("../config.zig");
const utils = @import("utils.zig");

const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const CSRF_TOKEN_HEX_LEN: usize = 64;
pub const PLAYBACK_SECRET_HEX_LEN: usize = 64;
pub const PLAY_TOKEN_TTL_SECS: i64 = 6 * 60 * 60; // 6 hours

pub const AuthMethod = enum {
    cookie,
    bearer,
};

pub const MediaScope = enum {
    movie,
    episode,
};

/// Formats a TCP peer `IpAddress` as a plain IP string (unwrapping IPv4-mapped IPv6).
pub fn formatPeerIp(addr: std.Io.net.IpAddress, buf: *[64]u8) []const u8 {
    if (std.Io.net.Ip4Address.fromAny(addr)) |ip4| {
        return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{
            ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3],
        }) catch "127.0.0.1";
    }
    const ip6 = addr.ip6;
    const g0 = std.mem.readInt(u16, ip6.bytes[0..2], .big);
    const g1 = std.mem.readInt(u16, ip6.bytes[2..4], .big);
    const g2 = std.mem.readInt(u16, ip6.bytes[4..6], .big);
    const g3 = std.mem.readInt(u16, ip6.bytes[6..8], .big);
    const g4 = std.mem.readInt(u16, ip6.bytes[8..10], .big);
    const g5 = std.mem.readInt(u16, ip6.bytes[10..12], .big);
    const g6 = std.mem.readInt(u16, ip6.bytes[12..14], .big);
    const g7 = std.mem.readInt(u16, ip6.bytes[14..16], .big);
    if (g0 == 0 and g1 == 0 and g2 == 0 and g3 == 0 and g4 == 0 and g5 == 0 and g6 == 0 and g7 == 1) {
        return "::1";
    }
    return std.fmt.bufPrint(buf, "{x}:{x}:{x}:{x}:{x}:{x}:{x}:{x}", .{
        g0, g1, g2, g3, g4, g5, g6, g7,
    }) catch "::1";
}

/// Returns true if `peer_ip` exactly matches an entry in `trusted_proxies`.
pub fn isTrustedProxy(peer_ip: []const u8, trusted_proxies: []const []const u8) bool {
    const trimmed_peer = std.mem.trim(u8, peer_ip, " \t\r\n");
    for (trusted_proxies) |entry| {
        if (std.mem.eql(u8, trimmed_peer, std.mem.trim(u8, entry, " \t\r\n"))) {
            return true;
        }
    }
    return false;
}

/// Resolves the effective client IP from headers, honoring `X-Forwarded-For` / `X-Real-IP`
/// only when `peer_ip` is listed in `trusted_proxies` (WEB-17).
pub fn resolveClientIp(
    allocator: std.mem.Allocator,
    request: *std.http.Server.Request,
    peer_ip: []const u8,
    trusted_proxies: []const []const u8,
) ![]u8 {
    if (!isTrustedProxy(peer_ip, trusted_proxies)) {
        return try allocator.dupe(u8, peer_ip);
    }

    var xff: ?[]const u8 = null;
    var x_real_ip: ?[]const u8 = null;
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "x-forwarded-for")) {
            if (xff == null) xff = header.value;
        } else if (std.ascii.eqlIgnoreCase(header.name, "x-real-ip")) {
            if (x_real_ip == null) x_real_ip = header.value;
        }
    }

    if (xff) |val| {
        var hops = std.ArrayList([]const u8).empty;
        defer hops.deinit(allocator);

        var it = std.mem.splitScalar(u8, val, ',');
        while (it.next()) |raw_hop| {
            const hop = std.mem.trim(u8, raw_hop, " \t\r\n");
            if (hop.len > 0) try hops.append(allocator, hop);
        }

        if (hops.items.len > 0) {
            var i: usize = hops.items.len;
            while (i > 0) {
                i -= 1;
                if (!isTrustedProxy(hops.items[i], trusted_proxies)) {
                    return try allocator.dupe(u8, hops.items[i]);
                }
            }
            return try allocator.dupe(u8, hops.items[0]);
        }
    }

    if (x_real_ip) |val| {
        const trimmed = std.mem.trim(u8, val, " \t\r\n");
        if (trimmed.len > 0) {
            return try allocator.dupe(u8, trimmed);
        }
    }

    return try allocator.dupe(u8, peer_ip);
}

/// Returns true if cookies on this response should carry the `Secure` attribute (WEB-13).
pub fn isSecureRequest(
    request: *std.http.Server.Request,
    peer_ip: []const u8,
    config: *const config_mod.Config,
) bool {
    if (config.secure_cookies) return true;
    if (!isTrustedProxy(peer_ip, config.trusted_proxies)) return false;

    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "x-forwarded-proto")) {
            var it = std.mem.splitScalar(u8, header.value, ',');
            if (it.next()) |first_proto| {
                const trimmed = std.mem.trim(u8, first_proto, " \t\r\n");
                return std.ascii.eqlIgnoreCase(trimmed, "https");
            }
        }
    }
    return false;
}

/// Derives a deterministic session-bound CSRF token via HMAC-SHA256 (WEB-13).
pub fn deriveCsrfToken(session_token: []const u8) [CSRF_TOKEN_HEX_LEN]u8 {
    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, "sratim-csrf-v1", session_token);
    return std.fmt.bytesToHex(mac, .lower);
}

/// Constant-time comparison for a 64-char hex CSRF token.
pub fn verifyCsrfToken(expected: [CSRF_TOKEN_HEX_LEN]u8, provided: []const u8) bool {
    const trimmed = std.mem.trim(u8, provided, " \t\r\n");
    if (trimmed.len != CSRF_TOKEN_HEX_LEN) return false;
    return std.crypto.timing_safe.eql([CSRF_TOKEN_HEX_LEN]u8, expected, trimmed[0..CSRF_TOKEN_HEX_LEN].*);
}

/// Extracts the `X-CSRF-Token` request header value if present.
pub fn extractCsrfHeader(request: *std.http.Server.Request) ?[]const u8 {
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "x-csrf-token")) {
            return std.mem.trim(u8, header.value, " \t\r\n");
        }
    }
    return null;
}

/// Checks whether an `Origin` header URL matches the request `Host` header.
pub fn checkOriginMatchesHost(origin: []const u8, host: []const u8) bool {
    const trimmed_origin = std.mem.trim(u8, origin, " \t\r\n");
    const trimmed_host = std.mem.trim(u8, host, " \t\r\n");
    if (trimmed_origin.len == 0 or trimmed_host.len == 0) return false;

    const after_scheme = if (std.mem.startsWith(u8, trimmed_origin, "https://"))
        trimmed_origin["https://".len..]
    else if (std.mem.startsWith(u8, trimmed_origin, "http://"))
        trimmed_origin["http://".len..]
    else
        return false;

    const authority = if (std.mem.indexOfScalar(u8, after_scheme, '/')) |slash|
        after_scheme[0..slash]
    else
        after_scheme;

    return std.ascii.eqlIgnoreCase(authority, trimmed_host);
}

/// Resolves an allowed CORS `Origin` header value against same-origin (`Host`) and `allowed_origins` (WEB-01).
/// Never allows wildcard `"*"` or `"null"`. Returns the trimmed request `Origin` slice if permitted, else `null`.
pub fn resolveAllowedCorsOrigin(
    request: *std.http.Server.Request,
    allowed_origins: []const []const u8,
) ?[]const u8 {
    var origin_opt: ?[]const u8 = null;
    var host_opt: ?[]const u8 = null;
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "origin")) {
            if (origin_opt == null) origin_opt = header.value;
        } else if (std.ascii.eqlIgnoreCase(header.name, "host")) {
            if (host_opt == null) host_opt = header.value;
        }
    }

    const raw_origin = origin_opt orelse return null;
    const trimmed_origin = std.mem.trim(u8, raw_origin, " \t\r\n");
    if (trimmed_origin.len == 0) return null;
    if (std.ascii.eqlIgnoreCase(trimmed_origin, "null")) return null;

    const norm_origin = std.mem.trimEnd(u8, trimmed_origin, "/");
    if (host_opt) |host| {
        if (checkOriginMatchesHost(norm_origin, host)) {
            return trimmed_origin;
        }
    }

    for (allowed_origins) |entry| {
        const norm_allowed = std.mem.trimEnd(u8, std.mem.trim(u8, entry, " \t\r\n"), "/");
        if (norm_allowed.len == 0 or std.mem.eql(u8, norm_allowed, "*")) continue;
        if (std.ascii.eqlIgnoreCase(norm_origin, norm_allowed)) {
            return trimmed_origin;
        }
    }

    return null;
}

/// Validates CSRF for cookie-authenticated mutating requests.
/// When `allow_native_client` is true, requests lacking `Origin`, `Sec-Fetch-Site`, and `Referer`
/// (e.g. existing Android TV OkHttp clients) are permitted without a CSRF header while all browser
/// requests strictly require a valid `X-CSRF-Token`.
pub fn validateRequestCsrf(
    request: *std.http.Server.Request,
    expected_csrf: [CSRF_TOKEN_HEX_LEN]u8,
    allow_native_client: bool,
) bool {
    var csrf_hdr: ?[]const u8 = null;
    var has_browser_header = false;
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "x-csrf-token")) {
            csrf_hdr = header.value;
        } else if (std.ascii.eqlIgnoreCase(header.name, "sec-fetch-site") or
            std.ascii.eqlIgnoreCase(header.name, "origin") or
            std.ascii.eqlIgnoreCase(header.name, "referer"))
        {
            has_browser_header = true;
        }
    }

    if (csrf_hdr) |hdr| {
        return verifyCsrfToken(expected_csrf, hdr);
    }

    if (!allow_native_client) return false;
    return !has_browser_header;
}

/// Validates CSRF from a pre-extracted `X-CSRF-Token` header or a `_csrf` form field.
pub fn verifyFormOrHeaderCsrf(
    csrf_header_opt: ?[]const u8,
    body: []const u8,
    expected_csrf: [CSRF_TOKEN_HEX_LEN]u8,
) bool {
    if (csrf_header_opt) |hdr| {
        if (verifyCsrfToken(expected_csrf, hdr)) return true;
    }
    if (utils.getFormValue(body, "_csrf")) |form_tok| {
        return verifyCsrfToken(expected_csrf, form_tok);
    }
    return false;
}

/// Loads or generates the persisted server secret used to sign stateless playback tokens (WEB-01).
pub fn loadOrCreatePlaybackSecret(
    io: std.Io,
    app_dir: std.Io.Dir,
    config_secret: ?[]const u8,
) [PLAYBACK_SECRET_HEX_LEN]u8 {
    if (config_secret) |s| {
        const trimmed = std.mem.trim(u8, s, " \t\r\n");
        if (trimmed.len > 0) {
            var digest: [Sha256.digest_length]u8 = undefined;
            Sha256.hash(trimmed, &digest, .{});
            return std.fmt.bytesToHex(digest, .lower);
        }
    }

    var file_buf: [128]u8 = undefined;
    if (app_dir.readFile(io, ".sratim/playback_secret", &file_buf) catch null) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len == PLAYBACK_SECRET_HEX_LEN) {
            return trimmed[0..PLAYBACK_SECRET_HEX_LEN].*;
        }
    }

    var rand_bytes: [32]u8 = undefined;
    io.random(&rand_bytes);
    const hex = std.fmt.bytesToHex(rand_bytes, .lower);

    app_dir.createDirPath(io, ".sratim") catch {};
    app_dir.writeFile(io, .{ .sub_path = ".sratim/playback_secret", .data = &hex }) catch {};

    return hex;
}

/// Signs a stateless HMAC-SHA256 playback token scoped to a single movie or episode (`{m|e}.{id}.{exp}.{sig}`).
pub fn signPlaybackToken(
    allocator: std.mem.Allocator,
    secret: *const [PLAYBACK_SECRET_HEX_LEN]u8,
    scope: MediaScope,
    media_id: i64,
    now_unix: i64,
) ![]u8 {
    const exp = now_unix + PLAY_TOKEN_TTL_SECS;
    const prefix = if (scope == .movie) "m" else "e";

    var payload_buf: [96]u8 = undefined;
    const payload = try std.fmt.bufPrint(&payload_buf, "{s}.{d}.{d}", .{ prefix, media_id, exp });

    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, payload, secret);
    const sig_hex = std.fmt.bytesToHex(mac, .lower);

    return try std.fmt.allocPrint(allocator, "{s}.{s}", .{ payload, &sig_hex });
}

/// Verifies a scoped playback token's signature, media scope, media ID, and expiration.
pub fn verifyPlaybackToken(
    secret: *const [PLAYBACK_SECRET_HEX_LEN]u8,
    token: []const u8,
    expected_scope: MediaScope,
    expected_media_id: i64,
    now_unix: i64,
) bool {
    const last_dot = std.mem.lastIndexOfScalar(u8, token, '.') orelse return false;
    const payload = token[0..last_dot];
    const sig_hex = token[last_dot + 1 ..];
    if (sig_hex.len != 64) return false;

    var it = std.mem.splitScalar(u8, payload, '.');
    const scope_str = it.next() orelse return false;
    const id_str = it.next() orelse return false;
    const exp_str = it.next() orelse return false;
    if (it.next() != null) return false;

    const expected_prefix = if (expected_scope == .movie) "m" else "e";
    if (!std.mem.eql(u8, scope_str, expected_prefix)) return false;

    const media_id = std.fmt.parseInt(i64, id_str, 10) catch return false;
    if (media_id != expected_media_id) return false;

    const exp_unix = std.fmt.parseInt(i64, exp_str, 10) catch return false;
    if (exp_unix < now_unix) return false;

    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, payload, secret);
    const expected_sig = std.fmt.bytesToHex(mac, .lower);

    return std.crypto.timing_safe.eql([64]u8, expected_sig, sig_hex[0..64].*);
}

/// In-memory sliding-window + escalating-backoff rate limiter for login attempts (WEB-17).
pub const LoginRateLimiter = struct {
    pub const MAX_PAIR_FAILURES: u32 = 5;
    pub const MAX_IP_FAILURES: u32 = 20;
    pub const WINDOW_SECS: i64 = 300;
    pub const BASE_COOLDOWN_SECS: i64 = 60;
    pub const MAX_COOLDOWN_SECS: i64 = 900;
    pub const MAX_TRACKED_ENTRIES: usize = 4096;

    const RateBucket = struct {
        failures: u32 = 0,
        window_start: i64 = 0,
        locked_until: i64 = 0,
    };

    allocator: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    pair_buckets: std.StringHashMap(RateBucket),
    ip_buckets: std.StringHashMap(RateBucket),

    pub fn init(allocator: std.mem.Allocator) LoginRateLimiter {
        return .{
            .allocator = allocator,
            .pair_buckets = std.StringHashMap(RateBucket).init(allocator),
            .ip_buckets = std.StringHashMap(RateBucket).init(allocator),
        };
    }

    pub fn deinit(self: *LoginRateLimiter) void {
        var pit = self.pair_buckets.keyIterator();
        while (pit.next()) |k| self.allocator.free(k.*);
        self.pair_buckets.deinit();

        var iit = self.ip_buckets.keyIterator();
        while (iit.next()) |k| self.allocator.free(k.*);
        self.ip_buckets.deinit();
    }

    fn buildPairKey(allocator: std.mem.Allocator, client_ip: []const u8, username: []const u8) ![]u8 {
        const key = try allocator.alloc(u8, client_ip.len + 1 + username.len);
        @memcpy(key[0..client_ip.len], client_ip);
        key[client_ip.len] = 0;
        for (username, 0..) |ch, i| {
            key[client_ip.len + 1 + i] = std.ascii.toLower(ch);
        }
        return key;
    }

    fn evictExpired(self: *LoginRateLimiter, map: *std.StringHashMap(RateBucket), now_unix: i64) void {
        var to_remove = std.ArrayList([]const u8).empty;
        defer to_remove.deinit(self.allocator);

        var it = map.iterator();
        while (it.next()) |entry| {
            const b = entry.value_ptr.*;
            if (b.locked_until <= now_unix and now_unix - b.window_start >= WINDOW_SECS) {
                to_remove.append(self.allocator, entry.key_ptr.*) catch break;
            }
        }
        for (to_remove.items) |key| {
            if (map.fetchRemove(key)) |kv| {
                self.allocator.free(kv.key);
            }
        }
    }

    fn bumpBucket(
        self: *LoginRateLimiter,
        map: *std.StringHashMap(RateBucket),
        key: []const u8,
        now_unix: i64,
        threshold: u32,
    ) void {
        if (map.getPtr(key)) |b| {
            if (b.locked_until <= now_unix and now_unix - b.window_start >= WINDOW_SECS) {
                b.* = .{ .failures = 1, .window_start = now_unix, .locked_until = 0 };
            } else {
                b.failures +|= 1;
            }
            if (b.failures >= threshold) {
                const over = b.failures - threshold;
                const mult: i64 = @as(i64, 1) << @intCast(@min(over, 4));
                const cooldown = @min(BASE_COOLDOWN_SECS * mult, MAX_COOLDOWN_SECS);
                b.locked_until = @max(b.locked_until, now_unix + cooldown);
            }
            return;
        }

        if (map.count() >= MAX_TRACKED_ENTRIES) {
            self.evictExpired(map, now_unix);
            if (map.count() >= MAX_TRACKED_ENTRIES) return;
        }

        const owned_key = self.allocator.dupe(u8, key) catch return;
        map.put(owned_key, .{
            .failures = 1,
            .window_start = now_unix,
            .locked_until = 0,
        }) catch {
            self.allocator.free(owned_key);
        };
    }

    pub fn check(self: *LoginRateLimiter, io: std.Io, client_ip: []const u8, username: []const u8) ?u64 {
        const now = std.Io.Timestamp.now(io, .real).toSeconds();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.checkLocked(client_ip, username, now);
    }

    fn checkLocked(self: *LoginRateLimiter, client_ip: []const u8, username: []const u8, now_unix: i64) ?u64 {
        var max_wait: i64 = 0;
        if (self.ip_buckets.get(client_ip)) |ib| {
            if (ib.locked_until > now_unix) {
                max_wait = @max(max_wait, ib.locked_until - now_unix);
            }
        }

        const pair_key = buildPairKey(self.allocator, client_ip, username) catch {
            return if (max_wait > 0) @intCast(max_wait) else null;
        };
        defer self.allocator.free(pair_key);

        if (self.pair_buckets.get(pair_key)) |pb| {
            if (pb.locked_until > now_unix) {
                max_wait = @max(max_wait, pb.locked_until - now_unix);
            }
        }

        return if (max_wait > 0) @intCast(max_wait) else null;
    }

    pub fn recordFailure(self: *LoginRateLimiter, io: std.Io, client_ip: []const u8, username: []const u8) void {
        const now = std.Io.Timestamp.now(io, .real).toSeconds();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.recordFailureLocked(client_ip, username, now);
    }

    fn recordFailureLocked(self: *LoginRateLimiter, client_ip: []const u8, username: []const u8, now_unix: i64) void {
        self.bumpBucket(&self.ip_buckets, client_ip, now_unix, MAX_IP_FAILURES);

        const pair_key = buildPairKey(self.allocator, client_ip, username) catch return;
        defer self.allocator.free(pair_key);
        self.bumpBucket(&self.pair_buckets, pair_key, now_unix, MAX_PAIR_FAILURES);
    }

    pub fn recordSuccess(self: *LoginRateLimiter, io: std.Io, client_ip: []const u8, username: []const u8) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.recordSuccessLocked(client_ip, username);
    }

    fn recordSuccessLocked(self: *LoginRateLimiter, client_ip: []const u8, username: []const u8) void {
        const pair_key = buildPairKey(self.allocator, client_ip, username) catch return;
        defer self.allocator.free(pair_key);
        if (self.pair_buckets.fetchRemove(pair_key)) |kv| {
            self.allocator.free(kv.key);
        }
    }
};

// =========================================================================
// Unit Tests
// =========================================================================

test "WEB-17: resolveClientIp honors forwarded headers only from trusted proxies" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    try std.Io.Dir.cwd().createDirPath(io, "tmp");
    const tmp_path = "tmp/test_security_xff.http";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    const raw =
        "GET /login HTTP/1.1\r\n" ++
        "Host: localhost\r\n" ++
        "X-Forwarded-For: 198.51.100.1, 203.0.113.42, 10.0.0.2\r\n" ++
        "X-Forwarded-Proto: https\r\n\r\n";

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = raw });
    var file = try std.Io.Dir.cwd().openFile(io, tmp_path, .{ .mode = .read_only });
    defer file.close(io);

    var rbuf: [1024]u8 = undefined;
    var fr = file.reader(io, &rbuf);
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    var srv = std.http.Server.init(&fr.interface, &out.writer);
    var req = try srv.receiveHead();

    // Untrusted peer: ignores X-Forwarded-For and X-Forwarded-Proto
    const cfg_untrusted = config_mod.Config{ .port = 8000, .trusted_proxies = &.{"10.0.0.1"} };
    const ip_untrusted = try resolveClientIp(allocator, &req, "203.0.113.99", cfg_untrusted.trusted_proxies);
    defer allocator.free(ip_untrusted);
    try std.testing.expectEqualStrings("203.0.113.99", ip_untrusted);
    try std.testing.expect(!isSecureRequest(&req, "203.0.113.99", &cfg_untrusted));

    // Trusted proxy: walks right-to-left skipping trusted hops
    const cfg_trusted = config_mod.Config{ .port = 8000, .trusted_proxies = &.{ "127.0.0.1", "10.0.0.2" } };
    const ip_trusted = try resolveClientIp(allocator, &req, "127.0.0.1", cfg_trusted.trusted_proxies);
    defer allocator.free(ip_trusted);
    try std.testing.expectEqualStrings("203.0.113.42", ip_trusted);
    try std.testing.expect(isSecureRequest(&req, "127.0.0.1", &cfg_trusted));

    // Explicit secure_cookies=true overrides even without proxy
    const cfg_force_secure = config_mod.Config{ .port = 8000, .secure_cookies = true };
    try std.testing.expect(isSecureRequest(&req, "203.0.113.99", &cfg_force_secure));
}

test "WEB-13: CSRF derivation, strict vs native-client validation, and Origin check" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const csrf = deriveCsrfToken("deadbeef_session_token");
    try std.testing.expect(verifyCsrfToken(csrf, &csrf));
    try std.testing.expect(!verifyCsrfToken(csrf, "wrong"));
    try std.testing.expect(checkOriginMatchesHost("https://elvis.rus9n.com", "elvis.rus9n.com"));
    try std.testing.expect(!checkOriginMatchesHost("https://evil.example", "elvis.rus9n.com"));

    try std.Io.Dir.cwd().createDirPath(io, "tmp");
    const tmp_path = "tmp/test_security_csrf.http";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    // Native client (no Origin/Sec-Fetch-Site/Referer)
    {
        const raw = "POST /api/watch/event HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n";
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = raw });
        var file = try std.Io.Dir.cwd().openFile(io, tmp_path, .{ .mode = .read_only });
        defer file.close(io);
        var rbuf: [1024]u8 = undefined;
        var fr = file.reader(io, &rbuf);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&fr.interface, &out.writer);
        var req = try srv.receiveHead();

        try std.testing.expect(!validateRequestCsrf(&req, csrf, false));
        try std.testing.expect(validateRequestCsrf(&req, csrf, true));
    }

    // Browser request without CSRF token rejected even with allow_native_client=true
    {
        const raw = "POST /api/watch/event HTTP/1.1\r\nHost: localhost\r\nOrigin: https://evil.example\r\nContent-Length: 0\r\n\r\n";
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = raw });
        var file = try std.Io.Dir.cwd().openFile(io, tmp_path, .{ .mode = .read_only });
        defer file.close(io);
        var rbuf: [1024]u8 = undefined;
        var fr = file.reader(io, &rbuf);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&fr.interface, &out.writer);
        var req = try srv.receiveHead();

        try std.testing.expect(!validateRequestCsrf(&req, csrf, true));
    }

    // Browser request with valid X-CSRF-Token accepted
    {
        const raw = try std.fmt.allocPrint(allocator, "POST /api/watch/event HTTP/1.1\r\nHost: localhost\r\nOrigin: http://localhost\r\nX-CSRF-Token: {s}\r\nContent-Length: 0\r\n\r\n", .{&csrf});
        defer allocator.free(raw);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = raw });
        var file = try std.Io.Dir.cwd().openFile(io, tmp_path, .{ .mode = .read_only });
        defer file.close(io);
        var rbuf: [1024]u8 = undefined;
        var fr = file.reader(io, &rbuf);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&fr.interface, &out.writer);
        var req = try srv.receiveHead();

        try std.testing.expect(validateRequestCsrf(&req, csrf, false));
        try std.testing.expect(validateRequestCsrf(&req, csrf, true));
    }
}

test "WEB-01: signPlaybackToken and verifyPlaybackToken enforce scope, id, expiry, and signature" {
    const allocator = std.testing.allocator;
    const raw_secret: [32]u8 = @splat(0x42);
    const secret: [PLAYBACK_SECRET_HEX_LEN]u8 = std.fmt.bytesToHex(raw_secret, .lower);
    const now: i64 = 1_700_000_000;

    const tok = try signPlaybackToken(allocator, &secret, .movie, 42, now);
    defer allocator.free(tok);

    try std.testing.expect(verifyPlaybackToken(&secret, tok, .movie, 42, now));
    try std.testing.expect(verifyPlaybackToken(&secret, tok, .movie, 42, now + PLAY_TOKEN_TTL_SECS));
    try std.testing.expect(!verifyPlaybackToken(&secret, tok, .movie, 42, now + PLAY_TOKEN_TTL_SECS + 1));
    try std.testing.expect(!verifyPlaybackToken(&secret, tok, .episode, 42, now));
    try std.testing.expect(!verifyPlaybackToken(&secret, tok, .movie, 43, now));

    var tampered = try allocator.dupe(u8, tok);
    defer allocator.free(tampered);
    tampered[tampered.len - 1] = if (tampered[tampered.len - 1] == '0') '1' else '0';
    try std.testing.expect(!verifyPlaybackToken(&secret, tampered, .movie, 42, now));
}

test "WEB-17: LoginRateLimiter enforces pair lockout, backoff, success reset, and IP lockout" {
    var limiter = LoginRateLimiter.init(std.testing.allocator);
    defer limiter.deinit();

    const t0: i64 = 10_000;
    for (0..4) |_| {
        limiter.recordFailureLocked("1.2.3.4", "Alice", t0);
        try std.testing.expect(limiter.checkLocked("1.2.3.4", "alice", t0) == null);
    }

    // 5th failure locks (ip, alice) for 60s
    limiter.recordFailureLocked("1.2.3.4", "alice", t0);
    try std.testing.expectEqual(@as(?u64, 60), limiter.checkLocked("1.2.3.4", "ALICE", t0));
    // Different user on same IP is still allowed until IP limit is reached
    try std.testing.expect(limiter.checkLocked("1.2.3.4", "bob", t0) == null);

    // 6th failure escalates cooldown to 120s
    limiter.recordFailureLocked("1.2.3.4", "alice", t0);
    try std.testing.expectEqual(@as(?u64, 120), limiter.checkLocked("1.2.3.4", "alice", t0));

    // Success clears pair bucket
    limiter.recordSuccessLocked("1.2.3.4", "Alice");
    try std.testing.expect(limiter.checkLocked("1.2.3.4", "alice", t0) == null);

    // 20 total failures across usernames locks entire IP
    for (0..14) |i| {
        var ubuf: [16]u8 = undefined;
        const uname = try std.fmt.bufPrint(&ubuf, "u{d}", .{i});
        limiter.recordFailureLocked("1.2.3.4", uname, t0);
    }
    try std.testing.expect(limiter.checkLocked("1.2.3.4", "fresh_user", t0) != null);
}

test "WEB-01: resolveAllowedCorsOrigin enforces same-origin and configured allowlist" {
    const allocator = std.testing.allocator;
    const allowed = &[_][]const u8{ "https://cast.example.com/", "*" };

    // Missing Origin -> null
    {
        const raw = "GET /stream?id=1 HTTP/1.1\r\nHost: sratim.local:8000\r\n\r\n";
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expect(resolveAllowedCorsOrigin(&req, allowed) == null);
    }

    // Origin: null -> null
    {
        const raw = "GET /stream?id=1 HTTP/1.1\r\nHost: sratim.local:8000\r\nOrigin: null\r\n\r\n";
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expect(resolveAllowedCorsOrigin(&req, allowed) == null);
    }

    // Same-origin matching Host -> echoed Origin
    {
        const raw = "GET /stream?id=1 HTTP/1.1\r\nHost: sratim.local:8000\r\nOrigin: https://sratim.local:8000\r\n\r\n";
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expectEqualStrings("https://sratim.local:8000", resolveAllowedCorsOrigin(&req, allowed).?);
    }

    // Configured allowlist match (case-insensitive, trailing slash ignored in config) -> echoed Origin
    {
        const raw = "GET /stream?id=1 HTTP/1.1\r\nHost: sratim.local:8000\r\nOrigin: HTTPS://Cast.Example.com\r\n\r\n";
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expectEqualStrings("HTTPS://Cast.Example.com", resolveAllowedCorsOrigin(&req, allowed).?);
    }

    // Unlisted Origin rejected even when wildcard "*" is present in allowed_origins
    {
        const raw = "GET /stream?id=1 HTTP/1.1\r\nHost: sratim.local:8000\r\nOrigin: https://evil.example\r\n\r\n";
        var in_reader = std.Io.Reader.fixed(raw);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expect(resolveAllowedCorsOrigin(&req, allowed) == null);
    }
}
