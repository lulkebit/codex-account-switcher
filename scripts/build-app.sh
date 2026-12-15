#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
DIST_DIR="$PROJECT_DIR/dist"
APP_NAME="Codex Account Switcher.app"
mkdir -p "$DIST_DIR"
STAGING_DIR="$(mktemp -d "$DIST_DIR/.build-app.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

APP_PATH="$STAGING_DIR/$APP_NAME"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BIN_DIR/CodexAccountSwitcher" "$APP_PATH/Contents/MacOS/CodexAccountSwitcher"
cp Packaging/Info.plist "$APP_PATH/Contents/Info.plist"
/usr/bin/sips -s format png Packaging/AppIcon.svg --out "$STAGING_DIR/AppIcon.png" >/dev/null
ICONSET="$STAGING_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$STAGING_DIR/AppIcon.png" \
        --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    /usr/bin/sips -z "$retina" "$retina" "$STAGING_DIR/AppIcon.png" \
        --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP_PATH/Contents/Resources/AppIcon.icns"
/usr/bin/plutil -lint "$APP_PATH/Contents/Info.plist"
/usr/bin/codesign --force --sign "${SIGNING_IDENTITY:--}" "$APP_PATH"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"

rm -rf "$DIST_DIR/$APP_NAME"
mv "$APP_PATH" "$DIST_DIR/$APP_NAME"
printf 'Built and verified %s\n' "$DIST_DIR/$APP_NAME"
