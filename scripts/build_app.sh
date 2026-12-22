#!/usr/bin/env bash
# Build EchoWise.app from the Swift package.
#   bash scripts/build_app.sh                 -> dist/EchoWise.app for this Mac's chip (fast, for development)
#   UNIVERSAL=1 bash scripts/build_app.sh     -> Apple silicon + Intel universal binary (used by package_dmg.sh)
#   SIGN_ID="Developer ID Application: ..."   -> sign with a real identity instead of ad-hoc
#   ECHOWISE_NO_SANDBOX=1                       -> skip SwiftPM's manifest sandbox (needed when the build itself runs
#                                                inside a sandbox, e.g. started by an agent)
# Version comes from the VERSION file (bumped only by package_dmg.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(tr -d ' \n' < VERSION)"
APP="dist/EchoWise.app"

if [ "${UNIVERSAL:-0}" = "1" ]; then
  SCRATCH="${ECHOWISE_BUILD_DIR:-$HOME/Library/Caches/EchoWise-build-universal}"
  ARCH=(--arch arm64 --arch x86_64)
else
  SCRATCH="${ECHOWISE_BUILD_DIR:-$HOME/Library/Caches/EchoWise-build}"   # keep build products out of synced folders
  ARCH=()
fi
[ "${ECHOWISE_NO_SANDBOX:-0}" = "1" ] && ARCH+=(--disable-sandbox)
swift build -c release ${ARCH[@]+"${ARCH[@]}"} --scratch-path "$SCRATCH"
BIN="$(swift build -c release ${ARCH[@]+"${ARCH[@]}"} --scratch-path "$SCRATCH" --show-bin-path)/EchoWise"

[ -f Resources/AppIcon.icns ] || bash scripts/make_icon.sh
[ -x Vendor/whisper-cli ] || bash scripts/build_whisper.sh

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/EchoWise"
# Bundled transcription engine (universal, static; only system frameworks) -- no Homebrew needed.
cp Vendor/whisper-cli "$APP/Contents/MacOS/whisper-cli"
grep -o 'TAG="${WHISPER_TAG:-[^}]*' scripts/build_whisper.sh | sed 's/.*:-//' > "$APP/Contents/Resources/whisper-cli.version"
# A real identity also needs a secure timestamp: Apple's notary service rejects signatures without one.
TS=(); [ -n "${SIGN_ID:-}" ] && TS=(--timestamp)
codesign --force --options runtime ${TS[@]+"${TS[@]}"} --sign "${SIGN_ID:--}" "$APP/Contents/MacOS/whisper-cli"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp CHANGELOG.md "$APP/Contents/Resources/CHANGELOG.md"   # shown in 设置 → 版本历史
# UI languages: Chinese source strings are the keys; en.lproj holds the English table. zh-Hans.lproj only needs to exist.
for L in Localization/*.lproj; do
  [ -d "$L" ] || continue
  mkdir -p "$APP/Contents/Resources/$(basename "$L")"
  cp "$L"/* "$APP/Contents/Resources/$(basename "$L")/"
done
[ -f CHANGELOG.en.md ] && cp CHANGELOG.en.md "$APP/Contents/Resources/CHANGELOG.en.md"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>EchoWise</string>
  <key>CFBundleDisplayName</key><string>EchoWise</string>
  <key>CFBundleIdentifier</key><string>app.echowise.EchoWise</string>
  <key>CFBundleExecutable</key><string>EchoWise</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
  <key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>EchoWise ${VERSION}</string>
  <key>NSMicrophoneUsageDescription</key><string>EchoWise 需要使用麦克风录制会议。录音只保存在这台 Mac 上。</string>
  <key>NSAudioCaptureUsageDescription</key><string>EchoWise 需要录制电脑播放的声音，以便录下 Teams 会议里其他参会人的声音。录音只保存在这台 Mac 上。</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>自动模式需要读取日历，找出你已接受的 Teams 会议并用会议标题命名录音。EchoWise 只读取，不会修改日历。</string>
  <key>NSCalendarsUsageDescription</key><string>自动模式需要读取日历，找出你已接受的 Teams 会议。EchoWise 只读取，不会修改日历。</string>
</dict></plist>
PLIST

ENT="scripts/EchoWise-direct.entitlements"
# Ad-hoc builds get a new cdhash every time, and macOS ties privacy grants (日历、屏幕录制…) to it, so each
# update silently lost them. Pin the designated requirement to the bundle identifier so grants survive updates.
if [ -z "${SIGN_ID:-}" ]; then
  codesign --force --options runtime --entitlements "$ENT" --sign - -r='designated => identifier "app.echowise.EchoWise"' "$APP"
else
  codesign --force --options runtime --timestamp --entitlements "$ENT" --sign "$SIGN_ID" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "built: $(pwd)/$APP  version=$VERSION  arch=$(lipo -archs "$APP/Contents/MacOS/EchoWise")"
