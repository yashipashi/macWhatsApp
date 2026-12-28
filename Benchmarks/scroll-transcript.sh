#!/bin/bash
# From the project root: Benchmarks/scroll-transcript.sh [source tree]
set -euo pipefail
cd "$(dirname "$0")/.."
src="${1:-.}/Sources"
mkdir -p build
work="$(mktemp -d "$PWD/build/transcript-bench.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v ffmpeg >/dev/null || { echo "Install ffmpeg to generate the synthetic fixtures." >&2; exit 1; }
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=1280x720:d=0.4' \
    -frames:v 1 "$work/image.jpg" -vf scale=384:-2 -frames:v 1 "$work/poster.jpg" \
    -vf scale=640:-2 -c:v mpeg4 -an "$work/movie.mp4"
extra=(Benchmarks/TranscriptScroll.m)
if [[ -f "$src/MWAppleAttachment.m" ]]; then extra+=("$src/MWAppleAttachment.m" -lsqlite3 -framework UniformTypeIdentifiers -framework CoreGraphics); fi
if [[ -f "$src/MWReelPlayer.m" ]]; then extra+=("$src/MWReelPlayer.m" -framework WebKit); fi
if [[ -f "$src/MWThumbnails.m" ]]; then extra+=("$src/MWThumbnails.m"); fi
xcrun clang -O2 -fobjc-arc -fblocks -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare \
    -I"$src" -I"${1:-.}/Bridge" -DMW_DEMO=1 \
    "$src"/{MWLocalization,MWTranscript,MWAnimated,MWFormatting,MWCopy}.m \
    "${extra[@]}" -framework Cocoa -framework CoreText -framework AVFoundation -framework AVKit \
    -framework QuartzCore -framework CoreMedia -framework ImageIO -framework Quartz \
    -o "$work/bench"
# Offscreen AVKit can repeat power-management diagnostics for every player.
# Preserve the full stderr on failure and keep successful results readable.
if ! "$work/bench" "$work" 2>"$work/stderr"; then
    cat "$work/stderr" >&2
    exit 1
fi
