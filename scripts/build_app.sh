#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/MacView.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "==> Building MacView and MacViewPMUHelper (release)..."
cd "$ROOT_DIR"
BUILD_FLAGS=(${SWIFT_BUILD_FLAGS:-})
swift build -c release ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"}

BIN_DIR="$(swift build -c release ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --show-bin-path)"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$BIN_DIR/MacView" "$MACOS_DIR/MacView"
cp "$BIN_DIR/MacViewPMUHelper" "$MACOS_DIR/MacViewPMUHelper"
chmod +x "$MACOS_DIR/MacView" "$MACOS_DIR/MacViewPMUHelper"

# Generate native macOS AppIcon.icns directly
swift "$ROOT_DIR/scripts/gen_icon.swift" "$RES_DIR/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>MacView</string>
    <key>CFBundleDisplayName</key>
    <string>MacView</string>
    <key>CFBundleIdentifier</key>
    <string>com.macview.monitor</string>
    <key>CFBundleVersion</key>
    <string>6</string>
    <key>CFBundleShortVersionString</key>
    <string>1.4.1</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>MacView</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing binaries..."
codesign --force --sign - "$MACOS_DIR/MacViewPMUHelper"
codesign --force --sign - "$APP_BUNDLE"

echo "==> Built successfully: $APP_BUNDLE"
