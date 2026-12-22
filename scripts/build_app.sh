#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="CiFm"
BUNDLE_ID="com.u2takey.cifm"
VERSION="1.1.0"
BUILD_NUMBER="1"
OUT_DIR="$ROOT_DIR/dist"
APP_DIR="$OUT_DIR/$APP_NAME.app"
ICON_ICNS="$ROOT_DIR/Resources/AppIcon.icns"

echo "==> 1. Generating AppIcon.icns..."
if [[ ! -f "$ICON_ICNS" ]]; then
  swift "$ROOT_DIR/scripts/generate_icon.swift" "$ROOT_DIR"
fi

echo "==> 2. Building Go sidecar (cifm-sidecar)..."
(
  cd "$ROOT_DIR/sidecar"
  mkdir -p bin
  go build -trimpath -ldflags="-s -w" -o bin/cifm-sidecar ./cmd/cifm-sidecar
)
SIDECAR_BIN="$ROOT_DIR/sidecar/bin/cifm-sidecar"
if [[ ! -f "$SIDECAR_BIN" ]]; then
  echo "Error: sidecar binary not found at $SIDECAR_BIN" >&2
  exit 1
fi

echo "==> 3. Building Swift release binary ($APP_NAME)..."
(
  cd "$ROOT_DIR/macos"
  swift build -c release --disable-sandbox
)
SWIFT_BIN="$(cd "$ROOT_DIR/macos" && swift build -c release --disable-sandbox --show-bin-path)/$APP_NAME"
if [[ ! -f "$SWIFT_BIN" ]]; then
  echo "Error: Swift binary not found at $SWIFT_BIN" >&2
  exit 1
fi

echo "==> 4. Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$SWIFT_BIN" "$APP_DIR/Contents/MacOS/$APP_NAME"
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"

cp "$SIDECAR_BIN" "$APP_DIR/Contents/Resources/cifm-sidecar"
chmod +x "$APP_DIR/Contents/Resources/cifm-sidecar"

cp "$ICON_ICNS" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>ci.fm</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

echo "==> 5. Signing $APP_DIR..."
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP_DIR/Contents/Resources/cifm-sidecar"
  codesign --force --deep --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP_DIR"
else
  codesign --force --sign - "$APP_DIR/Contents/Resources/cifm-sidecar"
  codesign --force --deep --sign - "$APP_DIR"
fi

echo ""
echo "✅ App bundle created:"
echo "   $APP_DIR"
