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

# 优先使用环境变量 SIGN_IDENTITY 或 keychain 中首个 Apple Development 证书（保持 TCC 权限在重编译后不失效），否则回退 ad-hoc
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY=$(security find-identity -v -p codesigning \
        | awk -F'"' '/Apple Development/ {print $2; exit}' || true)
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$APP"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "signed ad-hoc"
else
    echo "signed with: $SIGN_IDENTITY"
fi
echo "done: $APP"
