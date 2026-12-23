#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="简映"

echo "=========================================================="
echo "📦 Building ${APP_NAME} Release App & Standalone Installer"
echo "=========================================================="

# Clean up any legacy named build artifacts
rm -rf "build/SnapLite.app" \
       "build/SnapLite-Installer.pkg" \
       "build/SnapLite-Installer.zip"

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

echo "==> 4. Copying Info.plist and Resources (keeping existing AppIcon unchanged)..."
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

PKG_ROOT="build/pkg_staging_root"
PKG_OUTPUT="build/${APP_NAME}-Installer.pkg"
ZIP_OUTPUT="build/${APP_NAME}-Installer.zip"

echo "==> 6. Preparing installer staging directory..."
rm -rf "$PKG_ROOT" "$PKG_OUTPUT" "$ZIP_OUTPUT"
mkdir -p "$PKG_ROOT"

cp -R "$APP_BUNDLE" "$PKG_ROOT/${APP_NAME}.app"
xattr -cr "$PKG_ROOT" 2>/dev/null || true

echo "==> 7. Building macOS native .pkg installer ($PKG_OUTPUT)..."
pkgbuild \
  --root "$PKG_ROOT" \
  --install-location "/Applications" \
  --identifier "com.snaplite.app" \
  --version "3.0.2" \
  "$PKG_OUTPUT"

echo "==> 8. Creating clean compressed distribution archive ($ZIP_OUTPUT, no resource forks)..."
ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$ZIP_OUTPUT"

rm -rf "$PKG_ROOT"

APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
BIN_SIZE=$(du -sh "$MACOS_DIR/SnapLite" | cut -f1)
PKG_SIZE=$(du -sh "$PKG_OUTPUT" | cut -f1)
ZIP_SIZE=$(du -sh "$ZIP_OUTPUT" | cut -f1)

echo "=========================================================="
echo "✅ ${APP_NAME} Build & Installer Packaging Complete!"
echo "   Application : $APP_BUNDLE ($APP_SIZE, Binary: $BIN_SIZE)"
echo "   PKG Installer: $PKG_OUTPUT ($PKG_SIZE)"
echo "   ZIP Archive  : $ZIP_OUTPUT ($ZIP_SIZE)"
echo "=========================================================="
