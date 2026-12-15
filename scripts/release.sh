#!/bin/bash
# 生成公开下载的 dist/Slipboard.zip。用临时签名：开发证书里带有个人邮箱，且在别人的 Mac 上同样不受信任。
set -euo pipefail
cd "$(dirname "$0")/.."
SHITIE_ARCHS="arm64 x86_64" SHITIE_IDENTITY="-" scripts/build.sh
strip -S -x "dist/拾贴.app/Contents/MacOS/ShiTie"
codesign --force --options runtime --sign - "dist/拾贴.app"
codesign --verify --strict "dist/拾贴.app"
rm -f dist/Slipboard.zip
ditto -c -k --keepParent "dist/拾贴.app" dist/Slipboard.zip
shasum -a 256 dist/Slipboard.zip
