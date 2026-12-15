#!/bin/bash
# 编译并打包 dist/拾贴.app。固定用同一个证书签名，辅助功能授权才不会在重新编译后失效。
set -euo pipefail
cd "$(dirname "$0")/.."
# SHITIE_ARCHS 可指定多个架构，例如 "arm64 x86_64"。
archs=(); for a in ${SHITIE_ARCHS:-}; do archs+=(--arch "$a"); done
swift build -c release ${archs[@]+"${archs[@]}"}
binary="$(swift build -c release ${archs[@]+"${archs[@]}"} --show-bin-path)/ShiTie"
app="dist/拾贴.app"
rm -rf "$app" dist/icon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/ShiTie"
swift scripts/icon.swift dist/icon.iconset
iconutil -c icns dist/icon.iconset -o "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.shitie.app</string>
<key>CFBundleName</key><string>拾贴</string>
<key>CFBundleDisplayName</key><string>拾贴</string>
<key>CFBundleExecutable</key><string>ShiTie</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
identity="${SHITIE_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')}"
codesign --force --options runtime --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "完成：$app"
