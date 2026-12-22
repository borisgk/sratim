const std = @import("std");
pub const ac3_dec = @import("native/audio/ac3_dec.zig");
pub const eac3_dec = @import("native/audio/eac3_dec.zig");
pub const aac_dec = @import("native/audio/aac_dec.zig");
pub const aac_enc = @import("native/audio/aac_enc.zig");
pub const audio_fifo = @import("native/audio/fifo.zig");

pub const mp3_dec = @import("native/audio/mp3_dec.zig");
pub const dts_dec = @import("native/audio/dts_dec.zig");
pub const dsp = @import("native/audio/dsp.zig");

pub const EncodedAacFrame = struct {
    data: []u8,
    sample_count: u32 = 1024,
};

/// Standalone pure Zig audio transcoder that converts compressed audio packets (AC-3, E-AC-3, MP3, DTS, multichannel AAC)
/// into standardized 48kHz Stereo AAC frames for native fMP4 container muxing.
/// Operates 100% in pure Zig with zero FFmpeg dependencies.
pub const StreamAudioTranscoder = struct {
    pub const Decoder = union(enum) {
        ac3: ac3_dec.Ac3Decoder,
        eac3: *eac3_dec.Eac3Decoder,
        aac: aac_dec.AacDecoder,
        mp3: mp3_dec.Mp3Decoder,
        dts: *dts_dec.DtsDecoder,
    };

    allocator: std.mem.Allocator = std.heap.smp_allocator,
    target_channels: u8 = 2,
    is_pure_native: bool = true,
    current_in_rate: u32 = 48000,
    has_encoded: bool = false,
    native_fifo: audio_fifo.AudioFifo,
    native_aac_enc: aac_enc.AacEncoder,
    decoder: Decoder,
    resampler_l: ?dsp.HermiteResampler = null,
    resampler_r: ?dsp.HermiteResampler = null,

    // Comptime codec name tuples — single source of truth for codec matching.
    const ac3_codecs = .{ "A_AC3", "ac-3", "sac3" };
    const eac3_codecs = .{ "A_EAC3", "ec-3" };
    const aac_codecs = .{ "A_AAC", "mp4a" };
    const mp3_codecs = .{ "A_MPEG/L3", "A_MPEG/L2", "A_MPEG/L1", ".mp3", "mp3", "mp3 " };
    const dts_codecs = .{ "A_DTS", "dts ", "dtsc", "dtsh", "dts-hd" };

    /// Comptime-unrolled string match against a tuple of known codec names.
    fn matchesAny(codec_name: []const u8, comptime names: anytype) bool {
        inline for (names) |name| {
            if (std.mem.eql(u8, codec_name, name)) return true;
        }
        return false;
    }

    fn matchesDts(codec_name: []const u8) bool {
        return matchesAny(codec_name, dts_codecs) or std.mem.startsWith(u8, codec_name, "A_DTS/");
    }

    pub fn isNativeSupportedCodec(codec_name: []const u8) bool {
        return matchesAny(codec_name, ac3_codecs) or
            matchesAny(codec_name, eac3_codecs) or
            matchesAny(codec_name, aac_codecs) or
            matchesAny(codec_name, mp3_codecs) or
            matchesDts(codec_name);
    }

    pub fn initFromCodec(
        codec_name: []const u8,
        codec_private: ?[]const u8,
        channels: u16,
        sample_rate: u32,
        use_native_encoder: bool,
    ) !*StreamAudioTranscoder {
        _ = use_native_encoder;
        const allocator = std.heap.smp_allocator;
        const is_ac3 = matchesAny(codec_name, ac3_codecs);
        const is_eac3 = matchesAny(codec_name, eac3_codecs);
        const is_aac = matchesAny(codec_name, aac_codecs);
        const is_mp3 = matchesAny(codec_name, mp3_codecs);
        const is_dts = matchesDts(codec_name);

        if (!is_ac3 and !is_eac3 and !is_aac and !is_mp3 and !is_dts) {
            return error.UnsupportedAudioCodec;
        }

        const self = try allocator.create(StreamAudioTranscoder);
        errdefer allocator.destroy(self);

        var aac_dec_inst: ?aac_dec.AacDecoder = null;
        var effective_sample_rate = sample_rate;

        if (is_aac) {
            var d = aac_dec.AacDecoder.init();
            if (codec_private) |cp| {
                if (d.configureFromAudioSpecificConfig(cp)) {
                    effective_sample_rate = d.sample_rate;
                } else |_| {
                    d.setSampleRate(sample_rate);
                    d.channels = channels;
                }
            } else {
                d.setSampleRate(sample_rate);
                d.channels = channels;
            }
            aac_dec_inst = d;
        }

        const needs_resample = (effective_sample_rate != 48000 and effective_sample_rate > 0);

        const dec_union: Decoder = if (is_ac3)
            .{ .ac3 = ac3_dec.Ac3Decoder.init() }
        else if (is_eac3) blk: {
            const eac3_ptr = try allocator.create(eac3_dec.Eac3Decoder);
            eac3_ptr.initInPlace();
            break :blk .{ .eac3 = eac3_ptr };
        } else if (is_aac)
            .{ .aac = aac_dec_inst.? }
        else if (is_mp3)
            .{ .mp3 = mp3_dec.Mp3Decoder.init() }
        else if (is_dts) blk: {
            const dts_ptr = try allocator.create(dts_dec.DtsDecoder);
            dts_ptr.initInPlace();
            break :blk .{ .dts = dts_ptr };
        } else return error.UnsupportedAudioCodec;

        self.* = .{
            .allocator = allocator,
            .is_pure_native = true,
            .current_in_rate = if (effective_sample_rate > 0) effective_sample_rate else 48000,
            .has_encoded = false,
            .native_fifo = audio_fifo.AudioFifo.init(allocator),
            .native_aac_enc = aac_enc.AacEncoder.init(48000, 192000),
            .decoder = dec_union,
            .resampler_l = if (needs_resample) dsp.HermiteResampler.init(effective_sample_rate, 48000) else null,
            .resampler_r = if (needs_resample) dsp.HermiteResampler.init(effective_sample_rate, 48000) else null,
        };
        return self;
    }

    fn ensureResamplerRate(self: *StreamAudioTranscoder, rate: u32) void {
        if (rate == 0 or rate == self.current_in_rate) return;
        self.current_in_rate = rate;
        if (rate != 48000) {
            self.resampler_l = dsp.HermiteResampler.init(rate, 48000);
            self.resampler_r = dsp.HermiteResampler.init(rate, 48000);
        } else {
            self.resampler_l = null;
            self.resampler_r = null;
        }
    }

    /// Feeds a raw audio packet from demuxer into the transcoder and collects any ready AAC frames.
    pub fn transcodePacket(
        self: *StreamAudioTranscoder,
        allocator: std.mem.Allocator,
        raw_payload: []const u8,
        out_frames: *std.ArrayList(EncodedAacFrame),
    ) !void {
        switch (self.decoder) {
            .ac3 => |*dec| {
                var stereo_interleaved: [1536 * 2]f32 = undefined;
                if (dec.decodeFrame(raw_payload, &stereo_interleaved)) |n_samples| {
                    if (n_samples > 0) {
                        self.ensureResamplerRate(dec.sample_rate);
                        var planar_l: [1536]f32 = undefined;
                        var planar_r: [1536]f32 = undefined;
                        for (0..n_samples) |i| {
                            planar_l[i] = stereo_interleaved[i * 2];
                            planar_r[i] = stereo_interleaved[i * 2 + 1];
                        }
                        try self.writePlanarAndDrain(allocator, planar_l[0..n_samples], planar_r[0..n_samples], out_frames);
                    }
                } else |_| {
                    // Concealment silence: keep audio clock aligned if packet decode errors
                    try self.injectConcealmentSilence(allocator, 1536, out_frames);
                }
            },
            .eac3 => |dec| {
                // E-AC-3 packets may contain multiple concatenated syncframes (independent + dependent substreams, AUD-18)
                var off: usize = 0;
                var decoded_any = false;
                while (off + 6 <= raw_payload.len) {
                    if (raw_payload[off] != 0x0B or raw_payload[off + 1] != 0x77) {
                        off += 1;
                        continue;
                    }
                    const strmtyp = (raw_payload[off + 2] >> 6) & 3;
                    const frmsiz = (@as(usize, raw_payload[off + 2] & 0x07) << 8) | raw_payload[off + 3];
                    const frame_bytes = (frmsiz + 1) * 2;
                    if (frame_bytes < 6 or off + frame_bytes > raw_payload.len) break;

                    // Skip dependent substreams (strmtyp == 1); decode independent substreams (strmtyp == 0 or 2)
                    if (strmtyp != 1) {
                        var stereo_interleaved: [1536 * 2]f32 = undefined;
                        if (dec.decodeFrame(raw_payload[off .. off + frame_bytes], &stereo_interleaved)) |n_samples| {
                            if (n_samples > 0) {
                                decoded_any = true;
                                self.ensureResamplerRate(dec.sample_rate);
                                var planar_l: [1536]f32 = undefined;
                                var planar_r: [1536]f32 = undefined;
                                for (0..n_samples) |i| {
                                    planar_l[i] = stereo_interleaved[i * 2];
                                    planar_r[i] = stereo_interleaved[i * 2 + 1];
                                }
                                try self.writePlanarAndDrain(allocator, planar_l[0..n_samples], planar_r[0..n_samples], out_frames);
                            }
                        } else |_| {}
                    }
                    off += frame_bytes;
                }
                if (!decoded_any) {
                    try self.injectConcealmentSilence(allocator, 1536, out_frames);
                }
            },
            .aac => |*dec| {
                var stereo_interleaved: [2048]f32 = undefined;
                if (dec.decodeFrame(raw_payload, &stereo_interleaved)) |n_samples| {
                    if (n_samples > 0) {
                        self.ensureResamplerRate(dec.sample_rate);
                        var planar_l: [1024]f32 = undefined;
                        var planar_r: [1024]f32 = undefined;
                        for (0..n_samples) |i| {
                            planar_l[i] = stereo_interleaved[i * 2];
                            planar_r[i] = stereo_interleaved[i * 2 + 1];
                        }
                        try self.writePlanarAndDrain(allocator, planar_l[0..n_samples], planar_r[0..n_samples], out_frames);
                    }
                } else |_| {
                    try self.injectConcealmentSilence(allocator, 1024, out_frames);
                }
            },
            .mp3 => |*dec| {
                var stereo_interleaved: [1152 * 2]f32 = undefined;
                if (dec.decodeFrame(raw_payload, &stereo_interleaved)) |n_samples| {
                    if (n_samples > 0) {
                        self.ensureResamplerRate(dec.sample_rate);
                        var planar_l: [1152]f32 = undefined;
                        var planar_r: [1152]f32 = undefined;
                        for (0..n_samples) |i| {
                            planar_l[i] = stereo_interleaved[i * 2];
                            planar_r[i] = stereo_interleaved[i * 2 + 1];
                        }
                        try self.writePlanarAndDrain(allocator, planar_l[0..n_samples], planar_r[0..n_samples], out_frames);
                    }
                } else |_| {
                    try self.injectConcealmentSilence(allocator, 1152, out_frames);
                }
            },
            .dts => |dec| {
                var stereo_interleaved: [2048 * 2]f32 = undefined;
                if (dec.decodeFrame(raw_payload, &stereo_interleaved)) |n_samples| {
                    if (n_samples > 0) {
                        if (dec.last_header) |hdr| {
                            self.ensureResamplerRate(hdr.sample_rate);
                        }
                        var planar_l: [2048]f32 = undefined;
                        var planar_r: [2048]f32 = undefined;
                        for (0..n_samples) |i| {
                            planar_l[i] = stereo_interleaved[i * 2];
                            planar_r[i] = stereo_interleaved[i * 2 + 1];
                        }
                        try self.writePlanarAndDrain(allocator, planar_l[0..n_samples], planar_r[0..n_samples], out_frames);
                    }
                } else |_| {
                    try self.injectConcealmentSilence(allocator, 1024, out_frames);
                }
            },
        }
    }

    /// Emits smooth concealment silence (ramped down from previous audio sample if needed)
    /// to preserve audio clock timing on packet decode error without clicking.
    fn injectConcealmentSilence(
        self: *StreamAudioTranscoder,
        allocator: std.mem.Allocator,
        comptime count: usize,
        out_frames: *std.ArrayList(EncodedAacFrame),
    ) !void {
        var silence_l: [count]f32 = @splat(0.0);
        var silence_r: [count]f32 = @splat(0.0);

        // If FIFO has preceding samples, smoothly ramp down over up to 32 samples to prevent clicks
        if (self.native_fifo.size() > 0) {
            const last_l = self.native_fifo.left.items[self.native_fifo.left.items.len - 1];
            const last_r = self.native_fifo.right.items[self.native_fifo.right.items.len - 1];
            if (@abs(last_l) > 1e-4 or @abs(last_r) > 1e-4) {
                const ramp_len = @min(count, 32);
                for (0..ramp_len) |k| {
                    const factor = @as(f32, @floatFromInt(ramp_len - 1 - k)) / @as(f32, @floatFromInt(ramp_len));
                    silence_l[k] = last_l * factor;
                    silence_r[k] = last_r * factor;
                }
            }
        }
        try self.writePlanarAndDrain(allocator, &silence_l, &silence_r, out_frames);
    }

    fn writePlanarAndDrain(
        self: *StreamAudioTranscoder,
        allocator: std.mem.Allocator,
        planar_l: []const f32,
        planar_r: []const f32,
        out_frames: *std.ArrayList(EncodedAacFrame),
    ) !void {
        if (self.resampler_l) |*rl| {
            // Feed in chunks of <= 256 input samples so high upsample ratios (e.g. 8 kHz -> 48 kHz = 6x)
            // never exceed the 4096-sample output buffer and drop unconsumed input samples (AUD-15).
            var resampled_l: [4096]f32 = undefined;
            var resampled_r: [4096]f32 = undefined;
            const total_in = @min(planar_l.len, planar_r.len);
            var pos: usize = 0;
            while (pos < total_in) {
                const chunk = @min(total_in - pos, 256);
                const out_l_cnt = rl.process(planar_l[pos .. pos + chunk], &resampled_l);
                const out_r_cnt = if (self.resampler_r) |*rr| rr.process(planar_r[pos .. pos + chunk], &resampled_r) else out_l_cnt;
                const out_cnt = @min(out_l_cnt, out_r_cnt);
                if (out_cnt > 0) {
                    try self.native_fifo.write(resampled_l[0..out_cnt], resampled_r[0..out_cnt]);
                }
                pos += chunk;
            }
        } else {
            try self.native_fifo.write(planar_l, planar_r);
        }
        try self.drainNativeFifo(allocator, out_frames);
    }

    fn drainNativeFifo(self: *StreamAudioTranscoder, allocator: std.mem.Allocator, out_frames: *std.ArrayList(EncodedAacFrame)) !void {
        while (self.native_fifo.size() >= 1024) {
            var planar_l: [1024]f32 = undefined;
            var planar_r: [1024]f32 = undefined;
            _ = self.native_fifo.read(&planar_l, &planar_r);

            var aac_frame_buf: [8192]u8 = undefined;
            const aac_len = try self.native_aac_enc.encodeFrame(&planar_l, &planar_r, &aac_frame_buf);
            self.has_encoded = true;

            const frame_buf = try allocator.alloc(u8, aac_len);
            errdefer allocator.free(frame_buf);
            @memcpy(frame_buf, aac_frame_buf[0..aac_len]);

            try out_frames.append(allocator, EncodedAacFrame{
                .data = frame_buf,
                .sample_count = 1024,
            });
        }
    }

    /// Pushes silence samples into the FIFO and drains ready AAC frames.
    /// Preserves FIFO ordering and smooths MDCT overlap transitions without phase jumps or clicks.
    pub fn encodeSilenceSamples(
        self: *StreamAudioTranscoder,
        allocator: std.mem.Allocator,
        sample_count: usize,
        out_frames: *std.ArrayList(EncodedAacFrame),
    ) !void {
        const silence_zeros: [1024]f32 = @splat(0.0);
        var rem = sample_count;
        while (rem > 0) {
            const chunk = @min(rem, 1024);
            try self.native_fifo.write(silence_zeros[0..chunk], silence_zeros[0..chunk]);
            rem -= chunk;
        }
        try self.drainNativeFifo(allocator, out_frames);
    }

    /// Encodes silence corresponding to 1024 samples for gap concealment and timeline drift correction.
    /// Queues silence through the FIFO to preserve chronological ordering of pending decoder samples.
    pub fn encodeSilenceFrame(self: *StreamAudioTranscoder, allocator: std.mem.Allocator, out_frames: *std.ArrayList(EncodedAacFrame)) !void {
        try self.encodeSilenceSamples(allocator, 1024, out_frames);
    }

    /// Drops audio samples from the FIFO if audio has drifted ahead of video.
    /// Advances past the dropped samples and applies a smooth fade-in ramp to prevent clicks.
    pub fn dropSamples(self: *StreamAudioTranscoder, count: usize) void {
        const avail = self.native_fifo.size();
        if (avail <= count) {
            self.native_fifo.clear();
            return;
        }
        self.native_fifo.read_pos += count;
        const remaining = self.native_fifo.size();
        const fade_len: usize = @min(remaining, 32);
        const new_l = self.native_fifo.left.items[self.native_fifo.read_pos..];
        const new_r = self.native_fifo.right.items[self.native_fifo.read_pos..];
        for (0..fade_len) |i| {
            const w = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(fade_len));
            new_l[i] *= w;
            new_r[i] *= w;
        }
    }

    /// Flushes any remaining samples in the FIFO and the AAC encoder's 1024-sample MDCT overlap lookahead.
    pub fn flush(self: *StreamAudioTranscoder, allocator: std.mem.Allocator, out_frames: *std.ArrayList(EncodedAacFrame)) !void {
        try self.drainNativeFifo(allocator, out_frames);
        const remaining_samples = self.native_fifo.size();
        if (remaining_samples > 0) {
            var planar_l: [1024]f32 = @splat(0.0);
            var planar_r: [1024]f32 = @splat(0.0);
            _ = self.native_fifo.read(&planar_l, &planar_r);

            var aac_frame_buf: [8192]u8 = undefined;
            const aac_len = try self.native_aac_enc.encodeFrame(&planar_l, &planar_r, &aac_frame_buf);
            self.has_encoded = true;

            const frame_buf = try allocator.alloc(u8, aac_len);
            errdefer allocator.free(frame_buf);
            @memcpy(frame_buf, aac_frame_buf[0..aac_len]);

            try out_frames.append(allocator, EncodedAacFrame{
                .data = frame_buf,
                .sample_count = 1024,
            });
        }
        // Flush the encoder's 1024-sample MDCT overlap-add lookahead buffer
        if (self.has_encoded) {
            const zeros: [1024]f32 = @splat(0.0);
            var aac_frame_buf: [8192]u8 = undefined;
            const aac_len = try self.native_aac_enc.encodeFrame(&zeros, &zeros, &aac_frame_buf);
            self.has_encoded = false;

            const frame_buf = try allocator.alloc(u8, aac_len);
            errdefer allocator.free(frame_buf);
            @memcpy(frame_buf, aac_frame_buf[0..aac_len]);

            try out_frames.append(allocator, EncodedAacFrame{
                .data = frame_buf,
                .sample_count = 1024,
            });
        }
    }

    pub fn deinit(self: *StreamAudioTranscoder) void {
        switch (self.decoder) {
            .eac3 => |ptr| self.allocator.destroy(ptr),
            .dts => |ptr| self.allocator.destroy(ptr),
            else => {},
        }
        self.native_fifo.deinit();
        self.allocator.destroy(self);
    }
};
