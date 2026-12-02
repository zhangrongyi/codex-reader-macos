#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
binary_dir="$(swift build -c release --show-bin-path)"
app="$PWD/.build/app/CodexReader.app"
iconset="$PWD/.build/app/AppIcon.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Assets/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" Assets/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
install -m 755 "$binary_dir/CodexReader" "$app/Contents/MacOS/CodexReader"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.codexreader.mac</string>
<key>CFBundleName</key><string>CodexReader</string>
<key>CFBundleDisplayName</key><string>Codex 划词朗读</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleExecutable</key><string>CodexReader</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.3.0</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSAccessibilityUsageDescription</key><string>定位你在当前应用选中的文字，以便点击朗读。</string>
<key>NSServices</key>
<array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>划词朗读：朗读选中文字</string></dict>
<key>NSMessage</key><string>readSelectedText</string>
<key>NSRequiredContext</key><dict/>
<key>NSPortName</key><string>CodexReader</string>
<key>NSSendTypes</key><array><string>public.utf8-plain-text</string></array>
</dict></array>
</dict></plist>
PLIST
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !id { id=$2 } END { print id }')}"
codesign --force --options runtime --timestamp=none --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "$app"
