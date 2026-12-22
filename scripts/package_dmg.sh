#!/usr/bin/env bash
# Package a release: bump the version, build a universal (Apple silicon + Intel) EchoWise.app, wrap it in a DMG.
#   bash scripts/package_dmg.sh               -> asks: 大版本 / 中版本 / 小版本
#   bash scripts/package_dmg.sh --bump minor  -> non-interactive (major | minor | patch)
# Version format X.Y.Z: X = 大版本, Y = 中版本, Z = 小版本. Bumping X resets Y and Z; bumping Y resets Z.
set -euo pipefail
cd "$(dirname "$0")/.."

BUMP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --bump) BUMP="${2:-}"; shift 2 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done

OLD="$(tr -d ' \n' < VERSION)"
IFS=. read -r MA MI PA <<< "$OLD"
MA=$((10#${MA:-0})); MI=$((10#${MI:-0})); PA=$((10#${PA:-0}))   # "0.01" -> 0 / 1 / 0
if [ -z "$BUMP" ]; then
  echo "当前版本：$OLD"
  echo "  1) 大版本  -> $((MA + 1)).0.0"
  echo "  2) 中版本  -> $MA.$((MI + 1)).0"
  echo "  3) 小版本  -> $MA.$MI.$((PA + 1))"
  read -r -p "这次升级哪一级？[1/2/3] " ans
  case "$ans" in 1) BUMP=major ;; 2) BUMP=minor ;; 3) BUMP=patch ;; *) echo "已取消"; exit 1 ;; esac
fi
case "$BUMP" in
  major) NEW="$((MA + 1)).0.0" ;;
  minor) NEW="$MA.$((MI + 1)).0" ;;
  patch) NEW="$MA.$MI.$((PA + 1))" ;;
  *) echo "--bump 只能是 major / minor / patch" >&2; exit 2 ;;
esac

# Every release must be described in CHANGELOG.md (newest first, date only) before it is built.
if ! grep -q "^## ${NEW}（" CHANGELOG.md; then
  echo "CHANGELOG.md 里还没有「## ${NEW}（$(date +%Y-%m-%d)）」这一节。请先写好这次的更新说明再打包。" >&2
  exit 3
fi
echo "$NEW" > VERSION
trap 'echo "$OLD" > VERSION; echo "打包失败，版本号已恢复为 $OLD" >&2' ERR
UNIVERSAL=1 bash scripts/build_app.sh

DMG="dist/EchoWise-$NEW.dmg"
STAGE="$(mktemp -d)"
cp -R dist/EchoWise.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
bash scripts/dmg_notes.sh "$STAGE" "$NEW"
rm -f "$DMG"
hdiutil create -volname "EchoWise $NEW" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
trap - ERR
echo "$OLD -> $NEW"
echo "dmg: $(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"

# Version control: commit this release, tag it, and push when a remote is set up. A git problem never undoes the
# build that already succeeded; it only prints what to do.
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -n "$ROOT" ]; then
  (
    cd "$ROOT"
    git add -A
    if git diff --cached --quiet; then echo "git: 没有新的源码改动"; else git commit -q -m "EchoWise v$NEW" && echo "git: 已提交 v$NEW"; fi
    git tag -a "v$NEW" -m "EchoWise v$NEW" 2>/dev/null && echo "git: 已打标签 v$NEW" || echo "git: 标签 v$NEW 已存在"
    if ! git remote get-url origin >/dev/null 2>&1; then
      echo "git: 还没有远程仓库，只在本机提交"
    elif [ -t 0 ] && [ "${ECHOWISE_NO_PUSH:-}" != "1" ]; then
      # Only when you run the script yourself in a terminal: an automated run (an agent, nohup) never pushes main.
      git push -q origin main && git push -q origin "v$NEW" && echo "git: 已推送到 $(git remote get-url origin)" \
        || echo "git: 推送失败（网络或登录问题），稍后在 $ROOT 运行 git push origin main --tags"
    else
      echo "git: 已在本机提交并打标签；请在终端运行：cd \"$ROOT\" && git push origin main --tags"
    fi
  ) || echo "git: 版本管理这一步出错，安装包不受影响"
fi
