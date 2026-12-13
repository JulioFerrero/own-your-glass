#!/bin/sh
# 3492x1450 is the hero area of the launcher's wallpaper layout in 4K units.
# LG draws its welcome line and button over the right half, so the emblem
# sits on the left and that side stays dark.
# Needs node, Google Chrome and ImageMagick.
# Usage: design/icon/wallpaper.sh [query]    default query: variant=crimson
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ETC=$(CDPATH= cd -- "$HERE/../../etc" && pwd)

[ -d "$HERE/node_modules/three" ] || (cd "$HERE" && npm install --no-audit --no-fund)

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

node "$HERE/render.mjs" "$OUT/master.png@${1:-variant=crimson}"
# The emblem with its square background feathered away.
magick "$OUT/master.png" -filter Lanczos -resize 940x940 \
    \( -size 940x940 radial-gradient:white-black -level 0%,62% \) \
    -alpha off -compose CopyOpacity -composite "$OUT/emblem.png"
# A dark field, a red glow behind the emblem and a vignette to black, so it
# blends into the home's own background.
magick -size 3492x1450 xc:'#0a0807' \
    \( -size 2000x2000 radial-gradient:'#3d0a07'-'#0a0807' \) -geometry -160-276 -compose lighten -composite \
    \( -size 3492x1450 radial-gradient:white-'#1a1a1a' \) -compose multiply -composite \
    "$OUT/emblem.png" -geometry +370+254 -compose over -composite \
    -depth 8 -strip "$ETC/home-wallpaper.png"
echo "wrote $ETC/home-wallpaper.png ($(wc -c <"$ETC/home-wallpaper.png" | tr -d ' ') bytes)"
