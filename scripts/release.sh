#!/usr/bin/env bash
# Build the files of one EchoWise release into dist/release/ (the shared release workflow calls this on a v* tag):
#   bash scripts/release.sh 0.03
# Writes dist/release/EchoWise-<version>.dmg (universal, ad-hoc signed) and dist/release/notes.md (bilingual
# release notes from the CHANGELOG section of that version, ending with the DMG's SHA-256 the in-app updater reads).
# VERSION must already say <version> (the release pull request sets it); this script never changes git state.
set -euo pipefail
cd "$(dirname "$0")/.."
V="${1:?usage: release.sh <version>}"
[ "$(tr -d ' \n' < VERSION)" = "$V" ] || { echo "VERSION says $(cat VERSION), not $V. Bump it in the release pull request first." >&2; exit 1; }
for f in CHANGELOG.md CHANGELOG.en.md; do
  grep -q "^## ${V}[（ ]" "$f" || { echo "$f has no '## $V' section. Add it in the release pull request first." >&2; exit 1; }
done

# 1. Universal app. The transcription engine is built from its pinned source when it is not here yet (CI).
if [ ! -x Vendor/whisper-cli ]; then
  command -v cmake >/dev/null || brew install cmake
  bash scripts/build_whisper.sh
fi
UNIVERSAL=1 ECHOWISE_BUILD_DIR="${ECHOWISE_BUILD_DIR:-/tmp/echowise-universal}" bash scripts/build_app.sh
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/EchoWise.app/Contents/Info.plist)" = "$V" ]

# 2. DMG: the app, an Applications shortcut and the install notes.
mkdir -p dist/release
DMG="dist/release/EchoWise-$V.dmg"
STAGE="$(mktemp -d)"
cp -R dist/EchoWise.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
bash scripts/dmg_notes.sh "$STAGE" "$V"
rm -f "$DMG"
hdiutil create -volname "EchoWise $V" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"

# 3. Release notes: this version's CHANGELOG entries in both languages, install steps, SHA-256.
section() {  # section <file>: the lines under "## <V>…" up to the next "## "
  awk -v v="$V" 'index($0, "## " v) == 1 { on = 1; next } /^## / { on = 0 } on' "$1" | sed '/^[[:space:]]*$/d'
}
ZH="$(section CHANGELOG.md)"; EN="$(section CHANGELOG.en.md)"
cat > dist/release/notes.md <<EOF
**EchoWise —— 越用越懂你的离线会议助手** · *The offline meeting assistant that learns your vocabulary*

[中文](#中文) | [English](#english)

## 中文

### 本次更新
$ZH

完整版本历史见 [CHANGELOG](https://github.com/northmanor/EchoWise/blob/main/CHANGELOG.md)。

### 安装 / 更新

**已安装旧版本**：菜单 EchoWise → 检查更新…，一键下载、校验并替换。

**新安装，方式一：一行命令（推荐，不会出现「无法验证开发者」）**：打开「终端」，粘贴并回车：

\`\`\`bash
curl -fsSL https://raw.githubusercontent.com/northmanor/EchoWise/main/install.sh | bash
\`\`\`

**新安装，方式二：下载安装包**：下载下方的 \`EchoWise-$V.dmg\`，打开后把 **EchoWise** 拖进「应用程序」。安装包未经 Apple 公证，第一次打开需要允许一次：
- **macOS 15 及以后**：双击 EchoWise，提示框点「完成」→ 打开 **系统设置 → 隐私与安全性**，滚到最下方点 **「仍要打开」**，输入密码 → 再次双击，点「打开」。
- **macOS 14**：在「应用程序」里右键点 EchoWise → 打开 → 打开。

系统要求：macOS 14+，Apple 芯片或 Intel（通用二进制）。完整使用指南见 [README](https://github.com/northmanor/EchoWise#新用户使用指南)。

## English

### What's new
$EN

Full history: [CHANGELOG](https://github.com/northmanor/EchoWise/blob/main/CHANGELOG.en.md).

### Install / update

**Already installed**: menu EchoWise → Check for Updates… downloads, verifies and replaces the app in one click.

**New install, option 1: one command (recommended, no "unidentified developer" warning).** Open Terminal, paste and press Return:

\`\`\`bash
curl -fsSL https://raw.githubusercontent.com/northmanor/EchoWise/main/install.sh | bash
\`\`\`

**New install, option 2: download the installer.** Download \`EchoWise-$V.dmg\` below, open it and drag **EchoWise** into Applications. The installer is not notarized by Apple, so allow it once on first open:
- **macOS 15 and later**: double-click EchoWise, click "Done" in the prompt → open **System Settings → Privacy & Security**, scroll to the bottom and click **"Open Anyway"**, enter your password → double-click again and click "Open".
- **macOS 14**: in Applications, right-click EchoWise → Open → Open.

Requirements: macOS 14+, Apple silicon or Intel (universal binary). Full guide: [README (English)](https://github.com/northmanor/EchoWise/blob/main/README.en.md).

SHA-256：\`$SHA\`
EOF
echo "release $V: $DMG ($(du -h "$DMG" | cut -f1)), sha256 $SHA"
