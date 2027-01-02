# Sratim Architecture Documentation

Sratim is a self-hosted, high-performance, pure Zig media server built for **Zig 0.17.0**. It has zero C/libc dependencies, features in-memory embedded tables with write-ahead logging (WAL) and snapshot persistence, native MKV streaming with pure Zig audio transcoding (AC-3, E-AC-3, DTS, AAC), and a responsive web interface.

---

## 1. System Overview

```mermaid
flowchart TD
    Client["Clients & Browsers (Web / API)"]
    
    subgraph WebLayer ["Web Layer (src/web/)"]
        Server["HTTP Server (server.zig)"]
        Routers["Routers (routers/api.zig, api_v1.zig, admin.zig, etc.)"]
        Handlers["Handlers (handlers/library.zig, watch.zig, etc.)"]
        CatalogViews["Catalog UI (catalog/library.zig, details.zig)"]
        Templates["Templates & Assets (templates/*.html, style.css)"]
    end
    
    subgraph DBLayer ["Business / DB Facade (src/db/)"]
        Database["Database Facade (db.zig)"]
        DBServices["library.zig, metadata.zig, logging.zig, admin.zig, scanner.zig"]
    end
    
    subgraph StorageLayer ["Persistence & Engine (src/storage/)"]
        Storage["SratimStorage (engine.zig)"]
        LogsStorage["LogsStorage (logs_engine.zig)"]
        Tables["In-Memory Tables: users, sessions, libraries, movies, shows, episodes, credits"]
        Snapshots["Persistence: sratim.json / logs.json / WAL"]
    end
    
    subgraph MediaLayer ["Media Pipeline (src/media/)"]
        Streamer["MKV Streamer & Slicer (streamer.zig, native/mkv/)"]
        Transcoder["Audio Transcoding: AC-3, E-AC-3, DTS -> AAC"]
        TMDB["TMDb Metadata & Image Cache (tmdb/)"]
        Subs["Subtitles (subtitles.zig)"]
    end
    
    Client --> Server
    Server --> Routers
    Routers --> Handlers
    Routers --> CatalogViews
    CatalogViews --> Templates
    Handlers --> Database
    CatalogViews --> Database
    Database --> DBServices
    DBServices --> Storage
    DBServices --> LogsStorage
    Storage --> Tables
    Tables --> Snapshots
    Handlers --> MediaLayer
```

---

## 2. Directory & Module Breakdown

### `src/main.zig`
- Application entry point.
- Resolves configuration and data directories hierarchically: local `./config.json` (dev mode), macOS Homebrew paths (`/opt/homebrew/etc/sratim`, `/opt/homebrew/var/lib/sratim` or `/usr/local/etc/...`), or Linux system paths (`/etc/sratim`, `/var/lib/sratim`).
- Initializes configuration ([`src/config.zig`](file:///Users/borisk/Programming/Zig/sratim/src/config.zig)), storage engine ([`src/storage/engine.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/engine.zig)), and logs engine ([`src/storage/logs_engine.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/logs_engine.zig)).
- Starts the HTTP server loop and coordinates graceful shutdown.

### `src/storage/` — Embedded Database Engine
All database state is stored in memory using `zembed.Table` and persisted via JSON snapshots and write-ahead logs (WAL). No external database server (SQLite, PostgreSQL, etc.) is used.

- **[`src/storage/engine.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/engine.zig)** (`SratimStorage`):
  - Primary catalog storage coordinator protected by a read-write lock (`rwlock: std.Io.RwLock`).
  - Tables:
    - `users`: `Table(User)` (keyed by `username`)
    - `sessions`: `Table(Session)` (keyed by `token`)
    - `libraries`: `Table(Library)` (keyed by `id`, auto-increment)
    - `movies`: `Table(Movie)` (keyed by `id`, auto-increment)
    - `shows`: `Table(Show)` (keyed by `id`, auto-increment)
    - `episodes`: `Table(Episode)` (keyed by `id`, auto-increment)
    - `people`: `Table(Person)` (keyed by TMDb `id`)
    - `movie_credits`: `Table(MovieCredit)` (keyed by `id`, auto-increment)
    - `show_credits`: `Table(ShowCredit)` (keyed by `id`, auto-increment)
- **[`src/storage/schema.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig)**:
  - Strong struct definitions and memory management:
    - [`Library`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L45): ID, name, path, `LibraryType` (`.Movies`, `.Shows`, `.Other`), scan intervals.
    - [`Movie`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L65): ID, `library_id`, file path, clean name, title, TMDb ID, poster/backdrop, release date, file size, local thumbnail state (`has_thumb`, `thumb_version`), and lazily cached container probe fields (`duration_sec`, `audio_tracks_json`), all invalidated when `file_size` changes.
    - [`Show`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L114): ID, `library_id`, directory path, title, TMDb ID, overview, poster/backdrop, and local thumbnail state (`has_thumb`, `thumb_version`).
    - [`Episode`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L150): ID, `show_id`, file path, season, episode, title, overview, file size, local thumbnail state (`has_thumb`, `thumb_version`), and lazily cached container probe fields (`duration_sec`, `audio_tracks_json`), all invalidated when `file_size` changes.
    - [`Person`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L347): TMDb Person ID, name, profile image path, department.
    - [`MovieCredit`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L402) / [`ShowCredit`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L438): Links movies/shows to people, storing character name or crew job.
    - [`User`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L182) & [`Session`](file:///Users/borisk/Programming/Zig/sratim/src/storage/schema.zig#L206): Auth accounts, password hash/salt, admin flag, session tokens.
- **[`src/storage/snapshot.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/snapshot.zig)**:
  - Compact JSON (`.minified`) serialization and deserialization of `sratim.json` (512 MB load ceiling).
- **[`src/storage/logs_engine.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/logs_engine.zig)** & **[`src/storage/logs_wal.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/logs_wal.zig)**:
  - Tracks in-place resume progress (`playback_progress`, `episode_playback_progress`), immediate in-place hourly watch-time buckets (`watch_time_buckets`, automatically migrating legacy v1 raw heartbeat logs on startup), and capped login telemetry (`login_logs`, max 10,000 entries) persisted as compact JSON (`logs.json`, `logs.wal`).
- **[`src/storage/media/`](file:///Users/borisk/Programming/Zig/sratim/src/storage/media/)**:
  - `library.zig`: Library CRUD, including cascading cleanup of associated movies/shows/episodes/credits.
  - `movies.zig`: Movie querying, metadata unlinking, missing metadata search.
  - `shows.zig`: TV show and episode querying and linking.
- **[`src/storage/sort.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/sort.zig)**:
  - Natural sorting that ignores leading articles (`"A "`, `"An "`, `"The "`) so titles sort alphabetically by their core names.

### `src/db/` — Business Layer Facade
The `src/db/` module exposes ergonomic, thread-safe functions that abstract `SratimStorage` and `LogsStorage` for web handlers:
- **[`src/db/db.zig`](file:///Users/borisk/Programming/Zig/sratim/src/db/db.zig)**: Struct `Database` holding pointers to `catalog: ?*SratimStorage` and `logs: ?*LogsStorage`.
- **[`src/db/library.zig`](file:///Users/borisk/Programming/Zig/sratim/src/db/library.zig)**: `addLibrary`, `getLibraries`, `getLibraryById`, `renameLibrary`, `deleteLibrary`. Automatically persists snapshots.
- **[`src/db/scanner.zig`](file:///Users/borisk/Programming/Zig/sratim/src/db/scanner.zig)** & **[`src/utils/parser.zig`](file:///Users/borisk/Programming/Zig/sratim/src/utils/parser.zig)**: Resiliently traverses local filesystem directories (including symlinked and `DT_UNKNOWN` entries on Linux filesystems while skipping hidden dot-files and unreadable subdirectories) to ingest media into catalog tables, and extracts season/episode numbers from both relative season directory paths and filenames.
- **[`src/db/admin.zig`](file:///Users/borisk/Programming/Zig/sratim/src/db/admin.zig)**: Calculates aggregate counts (movies, shows, episodes, actors, directors, storage bytes).
- **[`src/db/logging.zig`](file:///Users/borisk/Programming/Zig/sratim/src/db/logging.zig)**: User playback progress and position persistence.
- **[`src/db/metadata.zig`](file:///Users/borisk/Programming/Zig/sratim/src/db/metadata.zig)**: TMDb search and manual matching.

### `src/web/` — Web & API Server
- **[`src/web/server.zig`](file:///Users/borisk/Programming/Zig/sratim/src/web/server.zig)**: Main connection listener routing HTTP requests.
- **Routers (`src/web/routers/`)**:
  - `api.zig`: Web UI API routes (`/api/library/rescan`, `/api/library/rename`, `/api/library/delete`, `/api/watch/event`, `/api/browse`, `/api/v1/admin/analytics`).
  - `api_v1.zig`: External REST API endpoints (`/api/v1/libraries`, `/api/v1/movie`, `/api/v1/show`, `/api/v1/episode`, `/api/v1/recently-watched`, etc.).
  - `admin.zig`: Admin panel routes (`/admin`, `/admin/users/toggle_admin`, etc.).
  - `auth.zig`: Web session login and logout.
  - `browse.zig`: Media catalog browsing and video player HTML rendering.
  - `static.zig`: Splits public embedded assets (`serveStaticAsset`: `/style.css?v=<comptime_fnv1a64_hash>` concatenated from `src/web/css/*.css` with lazy process-lifetime gzip cache + `Vary: Accept-Encoding`, favicon, preloaded Rubik variable font subsets, and WebP library card backgrounds under `/assets/*.webp`, all served with `Cache-Control: public, max-age=31536000, immutable`) from authenticated artwork (`serveImageAsset`: `/images/{category}/{size}/{filename}`, returning `401` when unauthenticated and `private, max-age=31536000, immutable` on success) — serving cached TMDb images (with on-demand proxy fetch) and transparently intercepting locally extracted video thumbnails matching `utils.parseLocalThumbFilename` (`local_{m|e|s}_{id}_v{ver}.jpg`) from `.sratim/cache/thumbs/{m|e|s}_{id}.jpg` with zero TMDb fallback. Catalog HTML responses use `utils.respondHtml` to gzip-compress payloads >= 1 KB when accepted by the client.
- **Handlers (`src/web/handlers/`)**:
  - `api_v1/`: External v1 JSON handlers (`auth.zig`, `library.zig`, `media.zig`) serving authentication, library items, zero-disk-I/O `GET /api/v1/show` (`audio_tracks: null` until probed, optional `?probe=1`, plus additive `duration_sec`, `progress_percent`, and `watched` episode fields), single-item write-through cached `GET /api/v1/movie` and `GET /api/v1/episode` (`runtime`, `duration_sec`, `resume_position`, `audio_tracks`, plus additive `next_episode`), and the recently-watched shelf.
  - `library.zig`: Request parsing, JSON serialization, and response writing for library actions.
  - `watch.zig`: Playback event recording.
  - `admin.zig`: Admin dashboard rendering.
- **Catalog Views (`src/web/catalog/`)**:
  - `library.zig`: Generates library view pages, including admin action controls (Rescan, Rename, Delete).
  - `details.zig`: Movie and TV show detail views with cast, crew, and seasons. Show episode rows render per-user progress bars, explicit **Resume** / **Play from start** (`&start=0`) actions when in progress (`> 10s` and `< 95%` / `< duration - 3s`), and **Watched** badges when completed, via shared `utils.classifyWatchState`.
  - `person.zig`: Actor/director filmography pages.
  - `cards.zig`: Reusable media card HTML generation.
- **Templates (`src/web/templates/`)**:
  - Responsive HTML templates (`admin.html`, `library_view.html`, `movie_details.html`, `show_details.html`, `person_details.html`, `login.html`, `dashboard.html`).
  - Web player frontend (`player.html`, `player.js`, `subtitles.js`, `player.css`, `stats.js`, `stats.css`): In-browser MSE video streaming engine, auto-hiding **Resumed at `MM:SS` · Start over** toast when resuming past `0:00`, manual **Next Episode** button (`Shift+N`), persistent **Auto-play** toggle (`localStorage`), near-end / post-playback **Up Next** overlay with 10s countdown and `Play Now`/`Cancel`/`Dismiss` controls, XSS-safe formatted subtitle renderer (`SubtitleRenderer` via `Document.parseHTML` with `DOMParser` fallback and strict DOM allowlist), audio track manager, Chromecast integration, and resilient back navigation supporting fullscreen exits and auto-hide controls.
- **Styling (`src/web/css/`)**:
  - Modular dark-UI stylesheets (`base.css`, `login.css`, `admin.css`, `catalog.css`, `details.css`) concatenated at `comptime` inside `handlers/static.zig` and linked via a content-hashed `/style.css?v=<hash>` URL across all HTML templates (zero inline stylesheet duplication, immutable browser caching). Standalone player styles remain isolated in `templates/player.css` and `templates/stats.css`.

### `src/media/` — Streaming & Native Transcoding Pipeline
- **[`src/media/native/mkv/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/mkv/) & [`src/media/native/isobmff/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/isobmff/)**:
  - Native Matroska (MKV) track parser and zero-copy video slicer (H.264/AVC, H.265/HEVC, and 8/10/12-bit AV1 with `av1C`-derived MSE codec strings and `DefaultDuration` timing) and MP4/ISOBMFF parser/slicer with `edts`/`elst` (v0 & v1) edit-list A/V sync alignment (`mp4_streamer.zig`) producing fragmented MP4 (fMP4) on the fly for browser playback.
- **Audio Transcoding ([`src/media/native/audio/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/))**:
  - Pure Zig decoders for AC-3 ([`src/media/native/audio/ac3/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/ac3/), including `bsid` 9/10 half/quarter-rate streams and `cmixlev`/`surmixlev` normalized downmix), E-AC-3 ([`src/media/native/audio/eac3/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/eac3/), including channel coupling, Spectral Extension `SPX`, Adaptive Hybrid Transform `AHT` via [`aht_tables.zig`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/eac3/aht_tables.zig), and `lorocmixlev`/`lorosurmixlev` normalized downmix), DTS ([`src/media/native/audio/dts/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/dts/)), MP3 ([`src/media/native/audio/mp3/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/mp3/)), and AAC ([`src/media/native/audio/aac/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/aac/), including ISO/IEC 14496-3 Table 4.8 `ID_CCE` parsing and dynamic multi-rate SWB selection in the encoder) that downmix and transcode to AAC-LC via [`StreamAudioTranscoder`](file:///Users/borisk/Programming/Zig/sratim/src/media/stream_audio_transcoder.zig) and the shared `@Vector`-accelerated MDCT/IMDCT engine ([`src/media/native/audio/mdct.zig`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/mdct.zig), [`src/media/native/audio/imdct.zig`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/imdct.zig) with both 512-point long-block and 256-point `blksw` short-block IMDCTs using ATSC A/52 $\alpha = 5.0$ KBD windowing) without external processes or libc dependencies.
- **Smart Video Thumbnail Extraction ([`src/media/native/thumbnailer.zig`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/thumbnailer.zig))**:
  - 100% Pure Zig thumbnail pipeline (`CURRENT_THUMB_VERSION = 7`) with zero external runtime binaries, triggered by the throttled background worker in [`src/media/fetcher.zig`](file:///Users/borisk/Programming/Zig/sratim/src/media/fetcher.zig) for unmatched movies, `.Other` videos, episodes missing `still_path`, and shows missing `poster_path`.
  - **Video I-Frame Decoders ([`src/media/native/video/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/video/))**: Native MKV/MP4 IDR keyframe sampler (`keyframe_sampler.zig`), shared `common.zig` (CABAC probability tables, `clipSample`, `ceilLog2`), Pure Zig H.264 I-frame decoder (`h264/`, 8-bit 4:2:0 Baseline/Main/High CAVLC & CABAC), Pure Zig HEVC I-frame decoder (`hevc/`, 8-bit Main & 10-bit Main 10 4:2:0 CABAC/WPP/Tiles including open-GOP CRA inline `st_ref_pic_set` & long-term RPS parsing, `comptime` inverse scan tables, and `@Vector`-accelerated symmetric IDCT/DST), Pure Zig AV1 key-frame decoder (`av1/`, 8-bit Main & 10-bit Main 4:2:0: `obu.zig`, `ec.zig` with `@Vector` branchless CDF updates, `cdf.zig`, `tables.zig`, `scan.zig` with `comptime`-generated 2D scans, `intra.zig`, `transform.zig`, `decoder.zig` supporting multi-tile, 128×128 superblocks, Loop Restoration entropy parsing for `WIENER`/`SGRPROJ`/`SWITCHABLE`, CfL, Filter Intra, directional upsampling, and all 19 transform sizes), and `@Vector(8, i32)` YUV420→RGB24 converter (`yuv.zig`). Verified against FFmpeg via `zig build test-video`.
  - **Image Selection, Scaling & Encoding ([`src/media/native/image/`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/image/))**: YUV-direct `vf_thumbnail`-style RGB 3×256 histogram mean-distance selector with black/white/flat rejection and Laplacian sharpness tie-breaker (`selector.zig`), aspect-aware center-crop & area/Q12 fixed-point bilinear scaler with precomputed X LUTs (`scaler.zig`: `684×1026` 2:3 posters, `960×540` 16:9 stills), and Pure Zig Baseline JFIF JPEG encoder with `@Vector(8, f32)` butterfly FDCT (`dsp.mulAdd`), transposed zigzag quantization, and 64-bit bit writer (`jpeg_encoder.zig`). Outputs are written atomically to `.sratim/cache/thumbs/{m|e|s}_{id}.jpg`.
- **[`src/media/subtitles.zig`](file:///Users/borisk/Programming/Zig/sratim/src/media/subtitles.zig)**:
  - Pure Zig MKV/MP4 SRT, ASS (converting inline `{\i1}`, `{\b1}`, `{\u1}`, `{\s1}`, and `{\r}` overrides into properly nested WebVTT tags), mov_text, and WebVTT subtitle extraction, streaming, and language-detection peeking, including Matroska `ContentEncodings` decoding (`zlib` decompression via `std.compress.flate` with a 1 MiB per-block zip-bomb cap and header stripping `ContentCompAlgo = 3`).
- **[`src/media/tmdb/`](file:///Users/borisk/Programming/Zig/sratim/src/media/tmdb/)**:
  - The Movie Database (TMDb) HTTP client and image asset downloader/caching.

---

## 3. Core Architectural Invariants & Rules

1. **Pure Zig (No Libc / No C Dependencies)**:
   - All code compiles purely with native Zig without linking libc (`-lc`).
   - Cross-compilation targets (`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`) build cleanly without system toolchains.

2. **Strict Filesystem Safety for Media Content**:
   - **Never delete or alter media files or folders on disk during catalog operations.**
   - Deleting a library or unlinking media must strictly purge records in memory (`SratimStorage`) and update the snapshot, leaving disk files completely untouched.

3. **In-Memory Tables & Snapshot Durability**:
   - Any mutating operation on `SratimStorage` (`addLibrary`, `renameLibrary`, `deleteLibrary`, `addOrUpdateMovie`, etc.) must be committed to the snapshot (`cat.snapshot() catch {}`) to maintain durability across restarts.
   - When deleting a parent entity (e.g., a library or a TV show), cascade the deletion to its children (`movies`, `shows`, `episodes`, `credits`) and deinitialize their heap memory with `self.allocator`.

4. **Security & Role-Based Access Control ([`src/web/security.zig`](file:///Users/borisk/Programming/Zig/sratim/src/web/security.zig))**:
   - **Authentication**: Supports both `Authorization: Bearer <token>` (preferred for API v1 clients) and `Cookie: session=<token>` (with conditional `; Secure` via `config.secure_cookies` or trusted-proxy `X-Forwarded-Proto: https`).
   - **CSRF & Logout**: Session-bound HMAC-SHA256 CSRF tokens exposed via `<meta name="csrf-token">` and `_csrf` hidden form inputs are strictly enforced on all cookie-authenticated `/api/*` mutations (`allow_native_client = false`; Bearer-authenticated requests are CSRF-exempt). `/logout` requires `POST` + CSRF and emits `Clear-Site-Data`.
   - **Rate Limiting & Trusted Proxies**: `config.trusted_proxies` gates `X-Forwarded-For` / `X-Real-IP` / `X-Forwarded-Proto` trust against the real TCP peer IP. `LoginRateLimiter` enforces sliding-window escalating backoff (`429 Too Many Requests` + `Retry-After`) on `POST /login` and `POST /api/v1/login`.
   - **Playback Tokens & CORS (Phase C Enforced)**: Stateless HMAC-SHA256 scoped `play_token` (`{m|e}.{id}.{exp}.{sig}`, 6h TTL, persisted secret in `config.playback_secret` or `.sratim/playback_secret`) is returned by `GET /api/v1/movie`, `GET /api/v1/episode`, `GET /api/v1/playback-token`, and embedded in `/player`. `/stream?`, `/subtitles?`, and `/api/v1/play?` require either a valid scoped `?token=` (with no session fallback when explicitly provided, so clients reliably receive `401` and refresh) or a valid Bearer/Cookie session; `OPTIONS` preflights pass through to handlers. Playback handlers replace wildcard CORS with same-origin + `config.allowed_origins` allowlist matching and `Vary: Origin` (Chromecast Default Media Receiver deployments can add `"https://www.gstatic.com"` to `allowed_origins`).
   - **Protected Artwork & Image Cache (WEB-07 Phase C)**: `/images/*` is served post-auth (`serveImageAsset`, returning `401 Unauthorized` when unauthenticated so native clients trigger re-authentication, never `302`) with `Cache-Control: private`. `/api/images/cache` requires `POST` + `is_admin` + CSRF (`405` on non-POST, `403` on non-admin/invalid CSRF).
   - Any route modifying system state, scanning folders, or performing administrative actions must guard with `if (!session_info.is_admin) return 403 Forbidden`.
   - Admin-only UI buttons (Rescan, Rename, Delete) must only be rendered into HTML when `is_admin == true`.

5. **Sorting Standards**:
   - Movie and show sorting must ignore leading articles (`"A"`, `"An"`, `"The"`) via [`src/storage/sort.zig`](file:///Users/borisk/Programming/Zig/sratim/src/storage/sort.zig).

6. **Test Hygiene**:
   - All tests must use `tmp/` for temporary test files, snapshots, and WAL logs.
   - All temporary files and test directories must be cleanly removed in `defer` blocks.
   - Tests are run via `zig build test --summary all`.

7. **SIMD & `comptime` DSP Optimization Standards**:
   - Precompute trigonometric twiddles, window functions, non-linear dequantization curves (`x^(4/3)`), scale-factor powers, and Huffman/group unpacking tables at `comptime` in `f64` precision and store them as `f32` / integer lookup tables.
   - **Target-Aware FMA ([`dsp.mulAdd`](file:///Users/borisk/Programming/Zig/sratim/src/media/native/audio/dsp.zig#L16-L22))**: Never call raw `@mulAdd` directly on `@Vector(N, f32)` in DSP code. On `x86_64` `-Dcpu=baseline` (SSE2 without FMA3), LLVM cannot lower IEEE-754 single-rounding `@mulAdd` to `mulps` + `addps` and instead scalarizes the vector into calls to `compiler_rt`'s software `fmaf` (`cvtss2sd` + `mulsd` + `addsd` + `cvtsd2ss`). Always use `dsp.mulAdd`, which checks `HAS_HW_FMA` at `comptime` to emit `@mulAdd` on `aarch64` NEON and `x86_64_v3` (FMA3), and inlined packed `a * b + c` (`mulps` + `addps`) on `x86_64` `baseline`.
   - Keep hot DSP math in native `f32` (`@log2`, `@exp2`, `@sqrt`, `@round`) rather than promoting to `f64`.
