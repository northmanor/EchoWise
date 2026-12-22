#!/bin/bash
# EchoWise one-line installer:
#   curl -fsSL https://raw.githubusercontent.com/northmanor/EchoWise/main/install.sh | bash
# Downloads the latest EchoWise-x.y.z.dmg from GitHub Releases, checks its SHA-256, copies EchoWise.app into
# /Applications (or ~/Applications) and opens it. A file fetched with curl carries no quarantine flag, so macOS
# does not ask to approve the unnotarized app ("仍要打开").
# Optional: ECHOWISE_VERSION=0.01 to install a specific release; ECHOWISE_DIR=~/Applications to choose the folder.
set -euo pipefail

REPO="northmanor/EchoWise"
say()  { printf '\033[1m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[31m错误：\033[0m%s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "EchoWise 只支持 macOS。"
OSV="$(sw_vers -productVersion)"; [ "${OSV%%.*}" -ge 14 ] || die "需要 macOS 14 或更高版本（当前 ${OSV}）。"
command -v curl >/dev/null || die "找不到 curl。"

if [ -n "${ECHOWISE_VERSION:-}" ]; then API="https://api.github.com/repos/$REPO/releases/tags/v${ECHOWISE_VERSION#v}"
else API="https://api.github.com/repos/$REPO/releases/latest"; fi
say "查询最新版本…"
JSON="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$API")" || die "连不上 GitHub，请检查网络后重试。"

# Pick the EchoWise-*.dmg asset, its URL and the sha256 GitHub reports for it. JavaScript for Automation ships
# with every Mac (python3 / jq may not: /usr/bin/python3 asks a new user to install developer tools).
PICK='function run(a){var d=JSON.parse(a[0]);var x=(d.assets||[]).filter(function(s){return /^EchoWise-.*\.dmg$/.test(s.name)})[0];
return [d.tag_name||"-",x?x.browser_download_url:"-",x&&x.digest?String(x.digest).replace("sha256:",""):"-",x?x.url:"-"].join(" ")}'
read -r TAG DMG_URL SHA API_URL <<<"$(/usr/bin/osascript -l JavaScript -e "$PICK" "$JSON" 2>/dev/null || echo "- - - -")"
[ "${DMG_URL:--}" != "-" ] || die "这个版本没有找到安装包（EchoWise-x.y.z.dmg）。"

WORK="$(mktemp -d)"; MNT="$WORK/mnt"
cleanup() { hdiutil detach -quiet "$MNT" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

say "下载 EchoWise ${TAG}…"
# github.com and its download CDN are sometimes unreachable where the API is not: retry, then go through the API.
ok=0
for i in 1 2 3; do
  if curl -fL --retry 2 --connect-timeout 15 --progress-bar -o "$WORK/EchoWise.dmg" "$DMG_URL"; then ok=1; break; fi
  if [ "${API_URL:--}" != "-" ] && curl -fL --retry 2 --connect-timeout 15 --progress-bar -H 'Accept: application/octet-stream' \
       -o "$WORK/EchoWise.dmg" "$API_URL"; then ok=1; break; fi
  sleep $((i * 2))
done
[ "$ok" = 1 ] || die "下载失败，请检查网络后重试，或到 https://github.com/$REPO/releases 手动下载。"
if [ "$SHA" != "-" ] && [ -n "$SHA" ]; then
  GOT="$(shasum -a 256 "$WORK/EchoWise.dmg" | cut -d' ' -f1)"
  [ "$GOT" = "$(echo "$SHA" | tr 'A-F' 'a-f')" ] || die "安装包校验不一致（可能下载不完整），已停止安装。"
  say "校验通过（SHA-256）"
fi

mkdir -p "$MNT"
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$WORK/EchoWise.dmg" || die "无法打开安装包。"
[ -d "$MNT/EchoWise.app" ] || die "安装包里没有找到 EchoWise.app。"

DEST="${ECHOWISE_DIR:-/Applications}"
if [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
if pgrep -xq EchoWise; then
  say "正在关闭运行中的 EchoWise…"
  osascript -e 'tell application "EchoWise" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do pgrep -xq EchoWise || break; sleep 0.5; done
  pgrep -xq EchoWise && die "EchoWise 还在运行（可能正在录音），请先手动退出再重试。"
fi
say "安装到 ${DEST}…"
rm -rf "$DEST/EchoWise.app.new"
ditto "$MNT/EchoWise.app" "$DEST/EchoWise.app.new"
xattr -dr com.apple.quarantine "$DEST/EchoWise.app.new" 2>/dev/null || true
rm -rf "$DEST/EchoWise.app"
mv "$DEST/EchoWise.app.new" "$DEST/EchoWise.app"

say "完成！正在打开 EchoWise ${TAG}"
open "$DEST/EchoWise.app"
echo "以后在 EchoWise 里点「检查更新」即可一键升级。使用指南：https://github.com/$REPO"
