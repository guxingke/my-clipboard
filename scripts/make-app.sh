#!/bin/bash
# 组装 MyClipboard.app（LSUIElement 菜单栏应用）
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/MyClipboard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MyClipboard "$APP/Contents/MacOS/"
cp scripts/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.gxk.myclipboard</string>
    <key>CFBundleName</key>
    <string>MyClipboard</string>
    <key>CFBundleDisplayName</key>
    <string>MyClipboard</string>
    <key>CFBundleExecutable</key>
    <string>MyClipboard</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force -s - "$APP"
echo "done: $APP"
