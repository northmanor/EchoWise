#!/usr/bin/env bash
# Writes 安装说明.txt (Chinese) and Install Notes.txt (English) into a DMG staging folder.
#   bash scripts/dmg_notes.sh <stage-dir> <version> [notarized]
# Pass "notarized" for a Developer ID notarized DMG: it opens with a double click, so no Gatekeeper steps.
set -euo pipefail
STAGE="$1"; VERSION="$2"; KIND="${3:-}"

if [ "$KIND" = "notarized" ]; then
  FIRST_OPEN="安装包已通过 Apple 公证，双击即可打开。"
  FIRST_OPEN_EN="This installer is notarized by Apple; just double-click to open."
else
  FIRST_OPEN="第一次打开时 macOS 会提示「无法验证开发者」或「Apple 无法检查其是否包含恶意软件」
（安装包没有经过 Apple 公证，只需要处理一次）：

  macOS 15（Sequoia）及以后：
    1. 双击 EchoWise，在提示框里点「完成」（不要点「移到废纸篓」）。
    2. 打开 系统设置 → 隐私与安全性，滚动到最下方，
       在「已阻止使用 EchoWise」旁点「仍要打开」，输入开机密码。
    3. 再次双击 EchoWise，点「打开」。

  macOS 14（Sonoma）：
    在「应用程序」里右键点 EchoWise → 打开，再点「打开」。

不想处理这一步？在「终端」里运行一行命令安装（见使用指南「安装」一节），
不会出现这个提示。"
  FIRST_OPEN_EN="The first time you open it, macOS may say it cannot verify the developer, or
that Apple could not check it for malicious software (the installer is not
notarized; you only need to do this once):

  macOS 15 (Sequoia) and later:
    1. Double-click EchoWise and click Done (not Move to Trash).
    2. Open System Settings > Privacy & Security, scroll to the bottom,
       click Open Anyway next to the EchoWise message, and enter your password.
    3. Double-click EchoWise again and click Open.

  macOS 14 (Sonoma):
    In Applications, right-click EchoWise > Open, then click Open.

Prefer to skip this? Install with one Terminal command instead (see the
Install section of the guide); you won't see this prompt."
fi

cat > "$STAGE/安装说明.txt" <<EOF
EchoWise v$VERSION —— 越用越懂你的离线会议助手

安装：把 EchoWise 拖到「Applications（应用程序）」文件夹。

$FIRST_OPEN

首次设置向导会引导你完成麦克风权限、选择大模型和测试连接；
转录模型（约 1.6 GB）会在后台自动下载。

以后更新：菜单 EchoWise → 检查更新…，一键下载并替换，不用再处理上面的提示。

系统要求：macOS 14 或更高版本，Apple 芯片或 Intel 均可。
使用指南：https://github.com/northmanor/EchoWise
EOF

cat > "$STAGE/Install Notes.txt" <<EOF
EchoWise v$VERSION - the offline meeting assistant that learns your vocabulary

Install: drag EchoWise into the Applications folder.

$FIRST_OPEN_EN

The setup assistant walks you through microphone permission, choosing an LLM
and testing the connection; the transcription model (about 1.6 GB) downloads
in the background.

Updating later: menu EchoWise > Check for Updates... downloads and replaces the
app in one click, without the steps above.

The app is available in Simplified Chinese and English (Settings > About).

Requirements: macOS 14 or later, Apple silicon or Intel.
Guide: https://github.com/northmanor/EchoWise/blob/main/README.en.md
EOF
