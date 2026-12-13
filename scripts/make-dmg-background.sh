#!/usr/bin/env bash
#
# make-dmg-background.sh — render Assets/DMG/background.html into the disk
# image background used by build-release.sh.
#
# Writes Assets/DMG/background.tiff, a multi-resolution TIFF holding the
# 600×400 image and its 1200×800 @2x representation. Commit the TIFF so
# releases don't depend on Chrome.
#
# Requires Google Chrome.

set -euo pipefail

cd "$(dirname "$0")/.."

SRC="Assets/DMG/background.html"
OUT="Assets/DMG/background.tiff"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"

[[ -x "$CHROME" ]] || { echo "error: Chrome not found at $CHROME (set CHROME)" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

render() {
  local scale="$1" out="$2"
  "$CHROME" --headless --disable-gpu --hide-scrollbars --no-first-run \
    --user-data-dir="$WORK/profile-$scale" \
    --window-size=600,400 --force-device-scale-factor="$scale" \
    --default-background-color=00000000 \
    --screenshot="$out" "file://$PWD/$SRC" >/dev/null 2>&1
  [[ -s "$out" ]] || { echo "error: Chrome did not write $out" >&2; exit 1; }
}

render 1 "$WORK/background.png"
render 2 "$WORK/background@2x.png"

check_size() {
  local file="$1" want_w="$2" want_h="$3" w h
  w=$(sips -g pixelWidth "$file" | awk '/pixelWidth/ {print $2}')
  h=$(sips -g pixelHeight "$file" | awk '/pixelHeight/ {print $2}')
  [[ "$w" == "$want_w" && "$h" == "$want_h" ]] \
    || { echo "error: $file is ${w}×${h}, expected ${want_w}×${want_h}" >&2; exit 1; }
}
check_size "$WORK/background.png" 600 400
check_size "$WORK/background@2x.png" 1200 800

tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$OUT" >/dev/null
echo "wrote $OUT"
