#!/bin/zsh
set -euo pipefail

REPO="martin68688/SiliconPulse"
ZIP_URL="https://github.com/${REPO}/releases/latest/download/SiliconPulse-macOS-AppleSilicon.zip"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "==> 正在下载最新版 SiliconPulse..."
curl -fL --progress-bar "${ZIP_URL}" -o "${TMP_DIR}/SiliconPulse.zip"

echo "==> 解压并安装至 /Applications/SiliconPulse.app..."
ditto -x -k "${TMP_DIR}/SiliconPulse.zip" "${TMP_DIR}"
pkill -x SiliconPulse 2>/dev/null || true
rm -rf "/Applications/SiliconPulse.app"
mv "${TMP_DIR}/SiliconPulse.app" "/Applications/SiliconPulse.app"
xattr -cr "/Applications/SiliconPulse.app"

echo "==> 启动 SiliconPulse..."
open "/Applications/SiliconPulse.app"
echo "==> 安装完成！请查看屏幕右上角菜单栏的 C / G 状态条。"
