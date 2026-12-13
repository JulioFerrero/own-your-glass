#!/bin/sh
# Needs node, Google Chrome and ImageMagick.
# Usage: design/icon/build.sh [query]    default query: variant=crimson
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
APP=$(CDPATH= cd -- "$HERE/../../app" && pwd)
IMAGES=$(CDPATH= cd -- "$HERE/../../docs" && pwd)/images
mkdir -p "$IMAGES"

[ -d "$HERE/node_modules/three" ] || (cd "$HERE" && npm install --no-audit --no-fund)

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

node "$HERE/render.mjs" "$OUT/master.png@${1:-variant=crimson}"

# A light unsharp after the downscale keeps the bevels crisp at TV size.
shrink() {
    magick "$OUT/master.png" -filter Lanczos -resize "${1}x$1" -unsharp "0x0.6+$2+0" -alpha off -strip "$3"
}
shrink 130 0.5 "$APP/largeIcon.png"
shrink 80 0.6 "$APP/icon.png"
magick "$OUT/master.png" -filter Lanczos -resize 512x512 \
    \( -size 512x512 xc:none -draw "roundrectangle 0,0 511,511 92,92" \) \
    -compose DstIn -composite -strip "$IMAGES/logo.png"
echo "wrote $APP/largeIcon.png (130), $APP/icon.png (80) and $IMAGES/logo.png (512)"
