#!/usr/bin/env bash
# Render Resources/AppIcon.svg -> Resources/AppIcon.icns (all macOS icon sizes).
# Uses a headless Chromium for SVG rasterisation (no rsvg/inkscape needed); override with CHROME=/path.
set -euo pipefail
cd "$(dirname "$0")/.."
SVG="Resources/AppIcon.svg"
OUT="Resources/AppIcon.icns"
CHROME="${CHROME:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-*/chrome-headless-shell 2>/dev/null | tail -1)}"
[ -x "$CHROME" ] || CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
[ -x "$CHROME" ] || { echo "需要 Chrome / chrome-headless-shell 来渲染 SVG（或设置 CHROME=路径）" >&2; exit 1; }

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/icon.html" <<HTML
<!doctype html><html><head><style>html,body{margin:0;background:transparent}img{display:block;width:1024px;height:1024px}</style></head>
<body><img src="file://$(pwd)/$SVG"></body></html>
HTML
"$CHROME" --headless --disable-gpu --hide-scrollbars --default-background-color=00000000 \
  --window-size=1024,1024 --screenshot="$WORK/icon_1024.png" "file://$WORK/icon.html" >/dev/null 2>&1

SET="$WORK/AppIcon.iconset"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon_1024.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); sips -z $d $d "$WORK/icon_1024.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT"
cp "$WORK/icon_1024.png" Resources/AppIcon-1024.png
echo "icon: $(pwd)/$OUT"
