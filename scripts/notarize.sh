#!/usr/bin/env bash
# Build a Developer ID signed + Apple-notarized EchoWise DMG that opens with a plain double-click.
#
# One-time setup (see README "签名与公证"):
#   1. Join the Apple Developer Program and create a "Developer ID Application" certificate in this Mac's keychain.
#   2. Store notary credentials in the keychain (an app-specific password from appleid.apple.com):
#        xcrun notarytool store-credentials echowise-notary \
#          --apple-id <your Apple ID> --team-id <TEAMID> --password <app-specific password>
#
# Then, for every release (does not change VERSION; bump it with package_dmg.sh or by hand first):
#   bash scripts/notarize.sh
# Optional env:
#   SIGN_ID="Developer ID Application: Name (TEAMID)"  -> pick the identity (default: the first Developer ID found)
#   NOTARY_PROFILE=echowise-notary                     -> keychain profile name used above
#   ECHOWISE_BUILD_DIR=/tmp/echowise-universal         -> build scratch path (keep it out of synced folders)
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-echowise-notary}"
if [ -z "${SIGN_ID:-}" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
fi
if [ -z "$SIGN_ID" ]; then
  echo "没有找到「Developer ID Application」证书。" >&2
  echo "「Apple Development」证书只能在自己的设备上调试，不能用来公证分发。" >&2
  echo "请先加入 Apple Developer Program，在 Xcode → Settings → Accounts → Manage Certificates 里创建 Developer ID Application 证书。" >&2
  exit 1
fi
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "钥匙串里没有可用的公证凭据「$PROFILE」。请先运行：" >&2
  echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <TEAMID> --password <App 专用密码>" >&2
  exit 1
fi

VERSION="$(tr -d ' \n' < VERSION)"
echo "签名身份：$SIGN_ID"
echo "版本：$VERSION"

# 1. Universal build, signed with Developer ID + hardened runtime + secure timestamp.
SIGN_ID="$SIGN_ID" UNIVERSAL=1 ECHOWISE_NO_SANDBOX="${ECHOWISE_NO_SANDBOX:-1}" \
  ECHOWISE_BUILD_DIR="${ECHOWISE_BUILD_DIR:-/tmp/echowise-universal}" bash scripts/build_app.sh
APP="dist/EchoWise.app"
codesign --verify --deep --strict --verbose=2 "$APP"

# 2. DMG with the app, an Applications shortcut and short install notes.
DMG="dist/EchoWise-$VERSION.dmg"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/安装说明.txt" <<EOF
EchoWise v$VERSION —— 越用越懂你的离线会议助手

安装：把 EchoWise 拖到「Applications（应用程序）」文件夹，然后双击打开。
首次设置向导会引导你完成麦克风权限、选择大模型和测试连接；
转录模型（约 1.6 GB）会在后台自动下载。

系统要求：macOS 14 或更高版本，Apple 芯片或 Intel 均可。
使用指南：https://github.com/northmanor/EchoWise
EOF
rm -f "$DMG"
hdiutil create -volname "EchoWise $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

# 3. Notarize (usually a few minutes) and staple the ticket so it also opens offline.
echo "提交公证（通常几分钟）…"
if ! xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait; then
  echo "公证没有通过。查看原因：xcrun notarytool log <上面的 submission id> --keychain-profile $PROFILE" >&2
  exit 1
fi
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

# 4. Gatekeeper check: this is what a new user's Mac decides on double-click.
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
echo "完成：$(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"
echo "SHA-256：$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
echo "发布：gh release upload v$VERSION \"$DMG\" --clobber --repo northmanor/EchoWise"
