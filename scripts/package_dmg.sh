#!/usr/bin/env bash
# Local release build for testing: bump VERSION, build a universal (Apple silicon + Intel) EchoWise.app, wrap it in
# a DMG. It never commits, tags or pushes: releases are published by the Release workflow from a v* tag (see README).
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

# Publishing is not done here: this script never commits, tags or pushes. Open a pull request with the VERSION and
# CHANGELOG change; after it merges, tag the merge commit and the Release workflow builds and publishes from the tag.
echo
echo "这个安装包只用于本机测试。正式发布："
echo "  1. 提交 VERSION 和 CHANGELOG 的改动，开 PR，标题 chore(release): v$NEW"
echo "  2. 合并后：git switch main && git pull --ff-only && git tag -a v$NEW -m \"EchoWise v$NEW\" && git push origin v$NEW"
echo "  3. GitHub 上的 Release 工作流会自动构建并发布安装包"
