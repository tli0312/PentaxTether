#!/bin/bash
# simulate-capture.sh — pretend a camera is copying a photo, slowly.
#
# Copies SOURCE into the watched folder in 20 pieces over a few seconds, the way
# a Wi-Fi transfer arrives. Tether Viewer should show the photo only once the
# copy has finished, never half of it.
#
# Usage:  scripts/simulate-capture.sh SOURCE_IMAGE [FOLDER] [SECONDS]
#         FOLDER defaults to ~/Pictures/Temp, SECONDS to 4.

set -euo pipefail

src="${1:-}"
dir="${2:-$HOME/Pictures/Temp}"
secs="${3:-4}"

[[ -f "$src" ]] || { echo "usage: $0 SOURCE_IMAGE [FOLDER] [SECONDS]" >&2; exit 1; }
[[ -d "$dir" ]] || { echo "error: not a folder: $dir" >&2; exit 1; }

ext="${src##*.}"
dst="$dir/SIM_$(date +%H%M%S).$ext"
size="$(stat -f %z "$src")"
pieces=20
block=$(( (size + pieces - 1) / pieces ))
pause="$(awk -v s="$secs" -v n="$pieces" 'BEGIN { printf "%.3f", s / n }')"

: > "$dst"
echo "Writing $dst in $pieces pieces over ${secs}s..."
for ((i = 0; i < pieces; i++)); do
    dd if="$src" bs="$block" skip="$i" count=1 2>/dev/null >> "$dst"
    sleep "$pause"
done
echo "Finished: $dst"
