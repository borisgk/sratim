const std = @import("std");
const builtin = @import("builtin");
const server = @import("web/server.zig");
const security = @import("web/security.zig");
const config_mod = @import("config.zig");
const db_mod = @import("db/db.zig");
const users_mod = @import("db/users.zig");
const logging_mod = @import("db/logging.zig");
const library_mod = @import("db/library.zig");
const scanner_mod = @import("db/scanner.zig");
const fetcher = @import("media/fetcher.zig");

pub const track_parser = @import("media/native/mkv/track_parser.zig");
pub const block_reader = @import("media/native/mkv/block_reader.zig");
pub const transcoder = @import("media/stream_audio_transcoder.zig");
pub const mkv_streamer = @import("media/native/mkv/mkv_streamer.zig");

/// The application entry point.
/// Initializes the asynchronous I/O backend and starts accepting incoming HTTP connections.
pub var app_dir: std.Io.Dir = undefined;

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.smp_allocator;

    // Handle CLI flags (--help / -h / --version / -v) before starting the server (STOR-17)
    {
        var arg_it = try init.args.iterateAllocator(gpa);
        defer arg_it.deinit();
        _ = arg_it.next(); // skip argv[0]
        while (arg_it.next()) |arg| {
            if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
                std.debug.print(
                    \\Sratim Media Server ({s})
                    \\Usage: sratim [--help | --version]
                    \\
                    \\Configuration is loaded from ./config.json (dev mode) or the platform system config directory.
                    \\
                , .{build_options.version});
                return;
            } else if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-v")) {
                std.debug.print("sratim {s}\n", .{build_options.version});
                return;
            }
        }
    }

    // Initialize the thread-based asynchronous I/O backend (uses epoll/kqueue under the hood)
    var t = std.Io.Threaded.init(gpa, .{});
    const io = t.io();

    var config_path: [:0]const u8 = "config.json";
    var data_dir: [:0]const u8 = "";
    var is_dev_mode = false;

    if (std.Io.Dir.cwd().access(io, "config.json", .{})) |_| {
        std.debug.print("Found local config.json, running in development mode.\n", .{});
        app_dir = std.Io.Dir.cwd();
        is_dev_mode = true;
    } else |_| {
        // Platform-aware path resolution:
        // macOS Homebrew: Apple Silicon -> /opt/homebrew, Intel -> /usr/local
        // Linux / other: /etc/sratim and /var/lib/sratim
        const is_darwin = builtin.os.tag == .macos;
        const is_aarch64 = builtin.cpu.arch == .aarch64;

        if (is_darwin) {
            if (is_aarch64) {
                config_path = "/opt/homebrew/etc/sratim/config.json";
                data_dir = "/opt/homebrew/var/lib/sratim";
            } else {
                config_path = "/usr/local/etc/sratim/config.json";
                data_dir = "/usr/local/var/lib/sratim";
            }
        } else {
            config_path = "/etc/sratim/config.json";
            data_dir = "/var/lib/sratim";
        }

        std.debug.print("Using config from: {s}\n", .{config_path});
        std.debug.print("Using data directory: {s}\n", .{data_dir});

        // Ensure parent directories exist
        if (std.fs.path.dirname(config_path)) |cfg_dir| {
            std.Io.Dir.cwd().createDirPath(io, cfg_dir) catch {};
        }
        std.Io.Dir.cwd().createDirPath(io, data_dir) catch {};

        // Auto-generate default configuration if missing
        if (std.Io.Dir.cwd().access(io, config_path, .{})) |_| {} else |_| {
            const default_config =
                \\{
                \\  "port": 8000,
                \\  "tmdb_access_token": "",
                \\  "tmdb_proxy": ""
                \\}
                \\
            ;
            if (std.Io.Dir.cwd().createFile(io, config_path, .{
                .permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600),
            })) |cfg_file| {
                defer cfg_file.close(io);
                cfg_file.writeStreamingAll(io, default_config) catch |err| {
                    std.debug.print("Notice: could not write default config at {s}: {}\n", .{ config_path, err });
                };
            } else |err| {
                std.debug.print("Notice: could not create default config at {s}: {}\n", .{ config_path, err });
            }
        }

        app_dir = std.Io.Dir.openDirAbsolute(io, data_dir, .{}) catch |err| {
            std.debug.print("Failed to open production data directory {s}: {}\n", .{ data_dir, err });
            return err;
        };
    }

    var config = try config_mod.Config.load(gpa, io, config_path);
    defer config.deinit(gpa);

    // Pure-Zig Storage paths
    const sratim_json_path = if (is_dev_mode) "sratim.json" else try std.fs.path.join(gpa, &.{ data_dir, "sratim.json" });
    const sratim_wal_path = if (is_dev_mode) "sratim.wal" else try std.fs.path.join(gpa, &.{ data_dir, "sratim.wal" });
    const persons_dir = if (is_dev_mode) ".sratim/persons" else try std.fs.path.join(gpa, &.{ data_dir, "persons" });
    std.Io.Dir.cwd().createDirPath(io, persons_dir) catch |err| {
        std.debug.print("Failed to ensure persons directory {s}: {}\n", .{ persons_dir, err });
    };
    std.debug.print("Person details directory: {s}\n", .{persons_dir});
    const logs_json_path = if (is_dev_mode) "logs.json" else try std.fs.path.join(gpa, &.{ data_dir, "logs.json" });
    const logs_wal_path = if (is_dev_mode) "logs.wal" else try std.fs.path.join(gpa, &.{ data_dir, "logs.wal" });

    defer if (!is_dev_mode) {
        gpa.free(sratim_json_path);
        gpa.free(sratim_wal_path);
        gpa.free(persons_dir);
        gpa.free(logs_json_path);
        gpa.free(logs_wal_path);
    };

    var sratim_storage = db_mod.engine.SratimStorage.init(gpa, io, sratim_json_path, sratim_wal_path, persons_dir);
    defer sratim_storage.deinit();

    var logs_storage = db_mod.logs_engine.LogsStorage.init(gpa, io, logs_json_path, logs_wal_path);
    defer logs_storage.deinit();

    // Load snapshots from disk (JSON snapshot + replay WAL if exists)
    if (sratim_storage.load()) |loaded| {
        if (loaded) {
            std.debug.print("Loaded catalog database snapshot from {s}\n", .{sratim_json_path});
        }
    } else |err| {
        std.debug.print("FATAL: Failed to load existing catalog database from {s}: {} (refusing to start and risk overwriting catalog)\n", .{ sratim_json_path, err });
        return err;
    }

    if (logs_storage.load()) |loaded| {
        if (loaded) {
            std.debug.print("Loaded logs & progress database snapshot from {s} (WAL: {s})\n", .{ logs_json_path, logs_wal_path });
        }
    } else |err| {
        std.debug.print("WARNING: Failed to load logs database from {s}: {}\n", .{ logs_json_path, err });
    }

    var shutdown_flag = std.atomic.Value(bool).init(false);

    // Start background checkpoint thread for periodic snapshot compaction (every 60s)
    const CheckpointCtx = struct {
        logs_storage: *db_mod.logs_engine.LogsStorage,
        io: std.Io,
        shutdown_flag: *std.atomic.Value(bool),
    };
    const checkpoint_worker = struct {
        fn run(ctx: CheckpointCtx) void {
            while (!ctx.shutdown_flag.load(.acquire)) {
                var elapsed: usize = 0;
                while (elapsed < 60 and !ctx.shutdown_flag.load(.acquire)) : (elapsed += 1) {
                    ctx.io.sleep(std.Io.Duration.fromSeconds(1), .awake) catch return;
                }
                if (ctx.shutdown_flag.load(.acquire)) break;
                ctx.logs_storage.snapshot() catch |err| {
                    if (err != error.SnapshotLoadFailed) {
                        std.debug.print("Checkpoint: failed to snapshot logs storage: {}\n", .{err});
                    }
                };
            }
        }
    }.run;

    const checkpoint_thread = try std.Thread.spawn(.{}, checkpoint_worker, .{CheckpointCtx{
        .logs_storage = &logs_storage,
        .io = io,
        .shutdown_flag = &shutdown_flag,
    }});
    defer {
        shutdown_flag.store(true, .release);
        checkpoint_thread.join();
    }

    var database = db_mod.Database.init(&sratim_storage, &logs_storage);

    try users_mod.ensureAdminExists(&database, io);

    std.debug.print("Scanning libraries for files...\n", .{});
    scanner_mod.scanLibraryFiles(&database, gpa, io) catch |err| {
        std.debug.print("Error scanning libraries: {}\n", .{err});
    };
    std.debug.print("Library scan complete.\n", .{});

    const fetcher_thread: ?std.Thread = fetcher.startFetcherThread(gpa, io, &database, config.getTmdbToken(), config.tmdb_proxy, &shutdown_flag) catch |err| blk: {
        std.debug.print("Failed to start TMDB fetcher: {}\n", .{err});
        break :blk null;
    };
    defer if (fetcher_thread) |ft| {
        shutdown_flag.store(true, .release);
        ft.join();
    };

    // Parse the loopback IP and start listening on port from config
    const addr = try std.Io.net.IpAddress.parseIp4("0.0.0.0", config.port);
    var srv = try std.Io.net.IpAddress.listen(&addr, io, .{ .reuse_address = true });
    defer srv.deinit(io);

    std.debug.print("Listening on http://0.0.0.0:{d}\n", .{config.port});

    const max_concurrent_connections: usize = 256;
    var active_connections = std.atomic.Value(usize).init(0);

    var login_rate_limiter = security.LoginRateLimiter.init(gpa);
    defer login_rate_limiter.deinit();

    const playback_secret = security.loadOrCreatePlaybackSecret(io, app_dir, config.playback_secret);

    const ConnectionCtx = struct {
        stream: std.Io.net.Stream,
        io: std.Io,
        config: *const config_mod.Config,
        database: *db_mod.Database,
        rate_limiter: *security.LoginRateLimiter,
        playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
        active_connections: *std.atomic.Value(usize),
    };
    const connection_worker = struct {
        fn run(ctx: ConnectionCtx) void {
            defer _ = ctx.active_connections.fetchSub(1, .acq_rel);
            server.handleConnection(ctx.stream, ctx.io, ctx.config, ctx.database, ctx.rate_limiter, ctx.playback_secret);
        }
    }.run;

    // Main server loop: accept connections forever
    while (!shutdown_flag.load(.acquire)) {
        // Blocks until a new client connects
        const stream = srv.accept(io) catch |err| {
            std.debug.print("Accept error: {}\n", .{err});
            continue;
        };

        const prev_active = active_connections.fetchAdd(1, .acq_rel);
        if (prev_active >= max_concurrent_connections) {
            _ = active_connections.fetchSub(1, .acq_rel);
            std.debug.print("Connection limit ({d}) reached, rejecting client\n", .{max_concurrent_connections});
            stream.socket.close(io);
            continue;
        }

        // Spawn a bounded OS thread to handle the client without crashing on resource exhaustion
        const thread = std.Thread.spawn(.{}, connection_worker, .{ConnectionCtx{
            .stream = stream,
            .io = io,
            .config = &config,
            .database = &database,
            .rate_limiter = &login_rate_limiter,
            .playback_secret = &playback_secret,
            .active_connections = &active_connections,
        }}) catch |err| {
            _ = active_connections.fetchSub(1, .acq_rel);
            std.debug.print("Failed to spawn connection thread: {}\n", .{err});
            stream.socket.close(io);
            continue;
        };

        // Detach the thread so it runs independently, allowing the main loop to instantly continue
        thread.detach();
    }
}

const build_options = @import("build_options");

test {
    _ = @import("media/subtitles.zig");
    _ = @import("media/subtitles_test.zig");
    _ = @import("media/metadata.zig");
    _ = @import("media/metadata_test.zig");
    _ = @import("media/tmdb.zig");
    _ = @import("media/tmdb_test.zig");
    _ = @import("media/native/metadata.zig");
    _ = @import("media/native/metadata_test.zig");
    _ = @import("media/native/detector.zig");
    _ = @import("media/native/detector_test.zig");
    _ = @import("media/native/isobmff.zig");
    _ = @import("media/native/isobmff_test.zig");
    _ = @import("media/native/fmp4_muxer.zig");
    _ = @import("media/native/fmp4_muxer_test.zig");
    _ = @import("media/native/mp4_streamer.zig");
    _ = @import("media/native/mp4_streamer_test.zig");
    _ = @import("media/native/subtitles.zig");
    _ = @import("media/native/subtitles_test.zig");
    _ = @import("media/native/subtitles/vtt.zig");
    _ = @import("media/native/subtitles/vtt_test.zig");
    _ = @import("media/native/languages.zig");
    _ = @import("media/native/languages_test.zig");
    _ = @import("media/native/codecs.zig");
    _ = @import("media/native/codecs_test.zig");
    _ = @import("media/native/ebml.zig");
    _ = @import("media/native/ebml_test.zig");
    _ = @import("media/native/cues.zig");
    _ = @import("media/native/cues_test.zig");
    _ = @import("media/native/mkv/track_parser.zig");
    _ = @import("media/native/mkv/track_parser_test.zig");
    _ = @import("media/native/mkv/gop_builder.zig");
    _ = @import("media/native/mkv/gop_builder_test.zig");
    _ = @import("media/native/mkv/mkv_streamer.zig");
    _ = @import("media/stream_audio_transcoder.zig");
    _ = @import("media/stream_audio_transcoder_test.zig");
    _ = @import("media/native/audio/mdct.zig");
    _ = @import("media/native/audio/mdct_test.zig");
    _ = @import("media/native/audio/imdct.zig");
    _ = @import("media/native/audio/imdct_test.zig");
    _ = @import("media/native/audio/dsp.zig");
    _ = @import("media/native/audio/dsp_test.zig");
    _ = @import("media/native/audio/dts_dec.zig");
    _ = @import("media/native/audio/dts_dec_test.zig");
    _ = @import("media/native/audio/ac3_dec.zig");
    _ = @import("media/native/audio/ac3_dec_test.zig");
    _ = @import("media/native/audio/eac3_dec.zig");
    _ = @import("media/native/audio/eac3_dec_test.zig");
    _ = @import("media/native/audio/aac_dec.zig");
    _ = @import("media/native/audio/aac_dec_test.zig");
    _ = @import("media/native/audio/aac_enc.zig");
    _ = @import("media/native/audio/aac_enc_test.zig");
    _ = @import("media/native/audio/mp3_dec.zig");
    _ = @import("media/native/audio/mp3_dec_test.zig");
    _ = @import("media/native/audio/mp3/decoder_test.zig");
    _ = @import("media/native/audio/fifo.zig");
    _ = @import("media/native/audio/fifo_test.zig");
    _ = @import("media/native/audio/aac/huffman_test.zig");
    _ = @import("media/native/audio/dts/header_test.zig");
    _ = @import("media/native/audio/dts/subband_test.zig");
    _ = @import("media/native/audio/dts/synthesis_test.zig");
    _ = @import("media/native/video/yuv.zig");
    _ = @import("media/native/video/keyframe_sampler.zig");
    _ = @import("media/native/video/h264/nal.zig");
    _ = @import("media/native/video/h264/decoder.zig");
    _ = @import("media/native/video/hevc/decoder.zig");
    if (build_options.test_video) {
        _ = @import("media/native/video/video_test.zig");
    }
    _ = @import("media/native/image/scaler.zig");
    _ = @import("media/native/image/selector.zig");
    _ = @import("media/native/image/jpeg_encoder.zig");
    _ = @import("storage/storage_test.zig");
    _ = @import("utils/parser.zig");
    _ = @import("db/scanner.zig");
    _ = @import("db/scanner_test.zig");
    _ = @import("db/analytics.zig");
    _ = @import("db/analytics_test.zig");
    _ = @import("db/admin.zig");
    _ = @import("db/admin_test.zig");
    _ = @import("storage/sort.zig");
    _ = @import("config.zig");
    _ = @import("web/utils.zig");
    _ = @import("web/utils_test.zig");
    _ = @import("web/security.zig");
    _ = @import("web/server.zig");
    _ = @import("web/handlers/static.zig");
    _ = @import("web/handlers/metadata/image_cache.zig");
    _ = @import("web/handlers/analytics_admin.zig");
    _ = @import("web/handlers/analytics_admin_test.zig");
    _ = @import("web/handlers/show.zig");
    _ = @import("web/handlers/show_test.zig");
    _ = @import("web/handlers/auth.zig");
    _ = @import("web/handlers/api_v1/auth.zig");
    _ = @import("web/handlers/api_v1/media.zig");
    _ = @import("web/handlers/player/common.zig");
    _ = @import("web/handlers/player/html.zig");
    _ = @import("web/handlers/player/raw.zig");
    _ = @import("web/catalog/cards_test.zig");
    if (build_options.test_audio) {
        _ = @import("media/native/audio/test_ac3_mkv.zig");
        _ = @import("media/native/audio/test_eac3_mkv.zig");
        _ = @import("media/native/audio/test_aac_mkv.zig");
        _ = @import("media/native/audio/test_mp3_mkv.zig");
    }
}
