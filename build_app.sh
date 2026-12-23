#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="简映"
APP_BUNDLE="build/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> 1. Preparing app bundle layout ($APP_BUNDLE)..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

echo "==> 2. Compiling ${APP_NAME} (Native Swift 6 / arm64, -Osize, WMO)..."
SWIFT_FILES=$(find Sources/SnapLite -name "*.swift")

swiftc -Osize -wmo \
  -target arm64-apple-macos14.0 \
  -framework Cocoa \
  -framework SwiftUI \
  -framework Vision \
  -framework CoreML \
  -framework NaturalLanguage \
  -framework Translation \
  -framework Carbon \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  -framework AVFoundation \
  -framework CryptoKit \
  -framework Security \
  $SWIFT_FILES \
  -o "$MACOS_DIR/SnapLite"

echo "==> 3. Stripping symbols for size optimization..."
strip -u -r "$MACOS_DIR/SnapLite" 2>/dev/null || true
chmod +x "$MACOS_DIR/SnapLite"

echo "==> 4. Copying Info.plist and Resources..."
cp Info.plist "$CONTENTS_DIR/Info.plist"
if [ -f "Resources/AppIcon.icns" ]; then
    cp Resources/AppIcon.icns "$RESOURCES_DIR/AppIcon.icns"
fi
if [ -f "Resources/AppIcon.png" ]; then
    cp Resources/AppIcon.png "$RESOURCES_DIR/AppIcon.png"
fi

echo "==> 5. Clearing extended attributes & Ad-hoc signing app bundle..."
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> 6. Syncing to /Applications/${APP_NAME}.app..."
if [ -d "/Applications" ]; then
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP_BUNDLE" "/Applications/${APP_NAME}.app"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/${APP_NAME}.app" 2>/dev/null || true
    echo "   Synced to /Applications/${APP_NAME}.app successfully!"
fi

APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
BIN_SIZE=$(du -sh "$MACOS_DIR/SnapLite" | cut -f1)
echo "=========================================="
echo "✅ Build Successful!"
echo "   Bundle: $APP_BUNDLE & /Applications/${APP_NAME}.app"
echo "   App Size: $APP_SIZE (Binary: $BIN_SIZE)"
echo "=========================================="
