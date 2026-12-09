#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="BrewBar"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"

cd "$ROOT_DIR"

echo "Building $APP_NAME (universal release: arm64 + x86_64)..."
swift build -c release --disable-sandbox --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --disable-sandbox --arch arm64 --arch x86_64 --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"

if [[ ! -x "$BIN_PATH" ]]; then
    echo "Error: expected binary at $BIN_PATH" >&2
    exit 1
fi

EXISTING_ICNS=""
if [[ -f "$RESOURCES_DIR/AppIcon.icns" ]]; then
    EXISTING_ICNS="$BUILD_DIR/AppIcon.cached.icns"
    cp "$RESOURCES_DIR/AppIcon.icns" "$EXISTING_ICNS"
fi

rm -rf "$APP_BUNDLE" "$ICONSET_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

if [[ -n "${EXISTING_ICNS}" && -f "${EXISTING_ICNS}" && "${REGENERATE_ICON:-0}" != "1" ]]; then
    mv "$EXISTING_ICNS" "$RESOURCES_DIR/AppIcon.icns"
else
    echo "Generating AppIcon.icns..."
    swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICONSET_DIR"
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
    rm -rf "$ICONSET_DIR"
fi

echo "Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built $APP_BUNDLE successfully."
