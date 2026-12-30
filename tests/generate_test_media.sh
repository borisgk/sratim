#!/bin/bash
# Generate tiny, deterministic synthetic test fixtures under tests/fixtures/
# for CI-ready native subtitle, metadata, and MKV/fMP4 streaming tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$SCRIPT_DIR/fixtures"
mkdir -p "$OUT_DIR"

AUDIO_ONLY=false
if [ "${1:-}" = "--audio-only" ]; then
  AUDIO_ONLY=true
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

if [ "$AUDIO_ONLY" = false ]; then

cat << 'EOF' > "$TMP_DIR/en.srt"
1
00:00:01,000 --> 00:00:03,000
Hello Synthetic Subtitles!

2
00:00:04,000 --> 00:00:05,500
Second Synthetic Cue
EOF

cat << 'EOF' > "$TMP_DIR/en_sdh.srt"
1
00:00:01,000 --> 00:00:03,000
[MUSIC PLAYING] Hello SDH Subtitles!

2
00:00:04,000 --> 00:00:05,500
[DOOR CLOSES] Second SDH Cue
EOF

cat << 'EOF' > "$TMP_DIR/he.ass"
[Script Info]
ScriptType: v4.00+
PlayResX: 384
PlayResY: 288

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,16,&Hffffff,&Hffffff,&H0,&H0,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,0

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,ASS: 1.0s to 3.0s
Dialogue: 0,0:00:04.00,0:00:05.50,Default,,0,0,0,,ASS: 4.0s to 5.5s
EOF

# 1. Multi-track subtitles MKV (stream 2: SRT, stream 3: SRT SDH, stream 4: ASS)
echo "Generating subs_multi.mkv..."
ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=6 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
  -i "$TMP_DIR/en.srt" \
  -i "$TMP_DIR/en_sdh.srt" \
  -i "$TMP_DIR/he.ass" \
  -map 0:v -map 1:a -map 2:s -map 3:s -map 4:s \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a aac -b:a 64k \
  -c:s:0 srt -c:s:1 srt -c:s:2 ass \
  -metadata:s:s:0 language=eng -metadata:s:s:0 title="English SRT" \
  -metadata:s:s:1 language=eng -metadata:s:s:1 title="English SDH" \
  -metadata:s:s:2 language=heb -metadata:s:s:2 title="Hebrew ASS" \
  "$OUT_DIR/subs_multi.mkv"

# 2. MP4 with mov_text subtitle track (stream 2)
echo "Generating subs_movtext.mp4..."
ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=6 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
  -i "$TMP_DIR/en.srt" \
  -map 0:v -map 1:a -map 2:s \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a aac -b:a 64k \
  -c:s mov_text \
  -metadata:s:s:0 language=eng -metadata:s:s:0 title="English MP4" \
  "$OUT_DIR/subs_movtext.mp4"

# 3. H.264 + multi-track stereo audio (track 1: AC-3 2.0, track 2: AAC 2.0) for passthrough, AC-3 transcode, and seek
echo "Generating h264_multi_audio.mkv..."
ffmpeg -v error -y \
  -f lavfi -i testsrc=duration=6:size=160x90:rate=24 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
  -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=6" \
  -map 0:v -map 1:a -map 2:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a:0 ac3 -ac:a:0 2 -b:a:0 128k \
  -c:a:1 aac -ac:a:1 2 -b:a:1 64k \
  -metadata:s:a:0 language=rus -metadata:s:a:0 title="AC3 2.0" \
  -metadata:s:a:1 language=heb -metadata:s:a:1 title="AAC 2.0" \
  "$OUT_DIR/h264_multi_audio.mkv"

# 4. H.264 + surround audio tracks (track 1: AAC 5.1, track 2: AC-3 5.1, track 3: E-AC-3 5.1, track 4: DTS 5.1)
echo "Generating surround_audio.mkv..."
ffmpeg -v error -y \
  -f lavfi -i color=c=navy:s=160x90:r=24:d=3 \
  -f lavfi -i "anoisesrc=color=pink:amplitude=0.05:sample_rate=48000:duration=3" \
  -filter_complex "[1:a]pan=5.1|FL=c0|FR=c0|FC=c0|LFE=0.2*c0|BL=0.5*c0|BR=0.5*c0,asplit=4[a1][a2][a3][a4]" \
  -map 0:v -map "[a1]" -map "[a2]" -map "[a3]" -map "[a4]" \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a:0 aac -b:a:0 128k \
  -c:a:1 ac3 -b:a:1 192k \
  -c:a:2 eac3 -b:a:2 192k \
  -c:a:3 dca -strict -2 -b:a:3 768k \
  -metadata:s:a:0 title="AAC 5.1" \
  -metadata:s:a:1 title="AC3 5.1" \
  -metadata:s:a:2 title="EAC3 5.1" \
  -metadata:s:a:3 title="DTS 5.1" \
  "$OUT_DIR/surround_audio.mkv"

# 5. HEVC (H.265) + AAC 2.0 for HEVC streaming and Cues seeking
echo "Generating hevc_aac.mkv..."
ffmpeg -v error -y \
  -f lavfi -i testsrc=duration=6:size=160x90:rate=24 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
  -map 0:v -map 1:a \
  -c:v libx265 -preset ultrafast -crf 35 -x265-params "keyint=24:min-keyint=24:scenecut=0:log-level=error" \
  -c:a aac -ac 2 -b:a 64k \
  "$OUT_DIR/hevc_aac.mkv"

# 6. AV1 10-bit + AAC 2.0 + SRT subtitle for 10-bit av1C MIME string, streaming, and Cues seeking
echo "Generating av1_10bit_aac.mkv..."
ffmpeg -v error -y \
  -f lavfi -i testsrc=duration=6:size=160x90:rate=24 \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
  -i "$TMP_DIR/en.srt" \
  -map 0:v -map 1:a -map 2:s \
  -c:v libsvtav1 -pix_fmt yuv420p10le -preset 12 -crf 45 -g 24 \
  -c:a aac -ac 2 -b:a 64k \
  -c:s srt \
  -metadata:s:s:0 language=eng -metadata:s:s:0 title="English" \
  "$OUT_DIR/av1_10bit_aac.mkv"

fi

# ==============================================================================
# Synthetic audio codec fixtures (replace movie-derived & testvideo/ inputs)
# Multi-frequency per-channel signals with periodic percussive transient pulses
# so blksw short blocks and cmixlev/surmixlev downmixing are actively exercised.
# ==============================================================================

STEREO_FILTER="aevalsrc=0.25*sin(2*PI*330*t)+0.15*sin(2*PI*880*t)+0.4*exp(-120*mod(t\\,0.25))*sin(2*PI*2400*t)|0.25*sin(2*PI*440*t)+0.15*sin(2*PI*1175*t)+0.4*exp(-120*mod(t+0.125\\,0.25))*sin(2*PI*3100*t):s=48000:d=3"
SURROUND_51_FILTER="aevalsrc=0.18*sin(2*PI*220*t)+0.35*exp(-120*mod(t\\,0.25))*sin(2*PI*2000*t)|0.18*sin(2*PI*330*t)+0.35*exp(-120*mod(t+0.125\\,0.25))*sin(2*PI*2600*t)|0.22*sin(2*PI*440*t)+0.12*sin(2*PI*1000*t)|0.10*sin(2*PI*60*t)|0.14*sin(2*PI*550*t)+0.25*exp(-100*mod(t+0.06\\,0.25))*sin(2*PI*3200*t)|0.14*sin(2*PI*660*t)+0.25*exp(-100*mod(t+0.18\\,0.25))*sin(2*PI*3700*t):s=48000:d=3:c=5.1"
SURROUND_51_24K_FILTER="aevalsrc=0.18*sin(2*PI*220*t)|0.18*sin(2*PI*330*t)|0.22*sin(2*PI*440*t)|0.10*sin(2*PI*60*t)|0.14*sin(2*PI*550*t)|0.14*sin(2*PI*660*t):s=24000:d=6:c=5.1"
MP3_STEREO_FILTER="aevalsrc=0.25*sin(2*PI*330*t)+0.15*sin(2*PI*880*t)|0.25*sin(2*PI*440*t)+0.15*sin(2*PI*1175*t):s=44100:d=3"

# 7. Raw AC-3 5.1 elementary fixture (10 frames = 15,360 bytes @ 384k) + FFmpeg ref PCM
echo "Generating audio_ac3_51.ac3 & audio_ac3_51_ref.pcm..."
ffmpeg -v error -y \
  -f lavfi -i "$SURROUND_51_FILTER" \
  -c:a ac3 -b:a 384k -f ac3 \
  "$TMP_DIR/ac3_51_full.ac3"
head -c 15360 "$TMP_DIR/ac3_51_full.ac3" > "$OUT_DIR/audio_ac3_51.ac3"
ffmpeg -v error -y -drc_scale 0 \
  -i "$OUT_DIR/audio_ac3_51.ac3" \
  -ac 2 -f f32le \
  "$OUT_DIR/audio_ac3_51_ref.pcm"

# 8. Raw DTS 5.1 elementary fixture (~1s @ 768k) + FFmpeg ref PCM
echo "Generating audio_dts_51.dts & audio_dts_51_ref.pcm..."
ffmpeg -v error -y \
  -f lavfi -i "$SURROUND_51_FILTER" -t 1 \
  -c:a dca -strict -2 -b:a 768k -f dts \
  "$OUT_DIR/audio_dts_51.dts"
ffmpeg -v error -y \
  -i "$OUT_DIR/audio_dts_51.dts" \
  -ac 2 -f f32le \
  "$OUT_DIR/audio_dts_51_ref.pcm"

# 9. AC-3 Stereo & 5.1 MKV fixtures
echo "Generating audio_ac3_stereo.mkv & audio_ac3_51.mkv..."
ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$STEREO_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a ac3 -ac 2 -b:a 192k \
  "$OUT_DIR/audio_ac3_stereo.mkv"

ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$SURROUND_51_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a ac3 -b:a 384k \
  "$OUT_DIR/audio_ac3_51.mkv"

# 10. E-AC-3 Stereo & 5.1 MKV fixtures
echo "Generating audio_eac3_stereo.mkv & audio_eac3_51.mkv..."
ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$STEREO_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a eac3 -ac 2 -b:a 192k \
  "$OUT_DIR/audio_eac3_stereo.mkv"

ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$SURROUND_51_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a eac3 -b:a 384k \
  "$OUT_DIR/audio_eac3_51.mkv"

# 11. AAC-LC Stereo, 5.1, and 24 kHz 5.1 MKV fixtures
echo "Generating audio_aac_stereo.mkv, audio_aac_51.mkv & audio_aac_24khz_51.mkv..."
ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$STEREO_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a aac -ac 2 -b:a 128k \
  "$OUT_DIR/audio_aac_stereo.mkv"

ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$SURROUND_51_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a aac -b:a 256k \
  "$OUT_DIR/audio_aac_51.mkv"

ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=6 \
  -f lavfi -i "$SURROUND_51_24K_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a aac -ar 24000 -b:a 192k \
  "$OUT_DIR/audio_aac_24khz_51.mkv"

# 12. MP3 Stereo (44.1 kHz) MKV fixture
echo "Generating audio_mp3_stereo.mkv..."
ffmpeg -v error -y \
  -f lavfi -i color=c=black:s=160x90:r=24:d=3 \
  -f lavfi -i "$MP3_STEREO_FILTER" \
  -map 0:v -map 1:a \
  -c:v libx264 -preset ultrafast -crf 35 -g 24 -keyint_min 24 -sc_threshold 0 \
  -c:a libmp3lame -ar 44100 -ac 2 -b:a 192k \
  "$OUT_DIR/audio_mp3_stereo.mkv"

echo "Generated fixtures in $OUT_DIR:"
ls -lh "$OUT_DIR"
