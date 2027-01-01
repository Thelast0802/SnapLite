#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="简映"
APP_VERSION="3.1.0"

echo "=========================================================="
echo "📦 Building ${APP_NAME} v${APP_VERSION} Release App & Standalone Installer"
echo "=========================================================="

# Clean up any legacy named build artifacts
rm -rf "build/SnapLite.app" \
       "build/SnapLite-Installer.pkg" \
       "build/SnapLite-Installer.zip"

APP_BUNDLE="build/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
APPEX_DIR="$CONTENTS_DIR/PlugIns/SnapLiteFinder.appex"
APPEX_MACOS_DIR="$APPEX_DIR/Contents/MacOS"

echo "==> 1. Preparing app bundle layout ($APP_BUNDLE)..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$APPEX_MACOS_DIR"

echo "==> 2. Compiling ${APP_NAME} main binary (Native Swift 6 / arm64, -Osize, WMO)..."
SWIFT_FILES=$(find Sources/SnapLite Sources/SnapLiteFinderKit -name "*.swift")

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

echo "==> 3. Compiling SnapLiteFinder.appex FinderSync extension..."
FINDER_SWIFT_FILES=$(find Sources/SnapLiteFinder Sources/SnapLiteFinderKit -name "*.swift")

swiftc -Osize -wmo \
  -target arm64-apple-macos14.0 \
  -application-extension \
  -framework Cocoa \
  -framework FinderSync \
  -framework Security \
  -Xlinker -e -Xlinker _NSExtensionMain \
  $FINDER_SWIFT_FILES \
  -o "$APPEX_MACOS_DIR/SnapLiteFinder"

echo "==> 4. Stripping symbols for size optimization..."
strip -u -r "$MACOS_DIR/SnapLite" 2>/dev/null || true
strip -S "$APPEX_MACOS_DIR/SnapLiteFinder" 2>/dev/null || true
chmod +x "$MACOS_DIR/SnapLite" "$APPEX_MACOS_DIR/SnapLiteFinder"

echo "==> 5. Copying Info.plists and Resources (keeping existing AppIcon unchanged)..."
cp Info.plist "$CONTENTS_DIR/Info.plist"
cp Resources/Finder/Info.plist "$APPEX_DIR/Contents/Info.plist"
if [ -f "Resources/AppIcon.icns" ]; then
    cp Resources/AppIcon.icns "$RESOURCES_DIR/AppIcon.icns"
fi
if [ -f "Resources/AppIcon.png" ]; then
    cp Resources/AppIcon.png "$RESOURCES_DIR/AppIcon.png"
fi

echo "==> 6. Clearing extended attributes & Dual signing app bundle..."
ENT_DIR=$(mktemp -d /tmp/snaplite-ent.XXXXXX)
trap 'rm -rf "$ENT_DIR"' EXIT

SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
GROUP_PREFIX="group"
if [ "$SIGN_IDENTITY" != "-" ]; then
    codesign --force --sign "$SIGN_IDENTITY" "$APPEX_MACOS_DIR/SnapLiteFinder"
    TEAM_ID=$(codesign -dvv "$APPEX_MACOS_DIR/SnapLiteFinder" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2}' | head -n 1)
    if [ -n "$TEAM_ID" ] && [ "$TEAM_ID" != "not set" ]; then
        GROUP_PREFIX="$TEAM_ID"
    fi
fi
APP_GROUP_ID="${GROUP_PREFIX}.com.snaplite.finder"

cat > "$ENT_DIR/finder.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>${APP_GROUP_ID}</string>
    </array>
</dict>
</plist>
EOF

cat > "$ENT_DIR/host.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>${APP_GROUP_ID}</string>
    </array>
</dict>
</plist>
EOF

xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ENT_DIR/finder.entitlements" "$APPEX_DIR"
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ENT_DIR/host.entitlements" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

PKG_ROOT="build/pkg_staging_root"
PKG_OUTPUT="build/${APP_NAME}-Installer.pkg"
ZIP_OUTPUT="build/${APP_NAME}-Installer.zip"

echo "==> 7. Preparing installer staging directory..."
rm -rf "$PKG_ROOT" "$PKG_OUTPUT" "$ZIP_OUTPUT"
mkdir -p "$PKG_ROOT"

cp -R "$APP_BUNDLE" "$PKG_ROOT/${APP_NAME}.app"
xattr -cr "$PKG_ROOT" 2>/dev/null || true

echo "==> 8. Building macOS native .pkg installer ($PKG_OUTPUT)..."
pkgbuild \
  --root "$PKG_ROOT" \
  --install-location "/Applications" \
  --identifier "com.snaplite.app" \
  --version "${APP_VERSION}" \
  "$PKG_OUTPUT"

echo "==> 9. Creating clean compressed distribution archive ($ZIP_OUTPUT, no resource forks)..."
ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$ZIP_OUTPUT"

rm -rf "$PKG_ROOT"

APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
BIN_SIZE=$(du -sh "$MACOS_DIR/SnapLite" | cut -f1)
EXT_SIZE=$(du -sh "$APPEX_DIR" | cut -f1)
PKG_SIZE=$(du -sh "$PKG_OUTPUT" | cut -f1)
ZIP_SIZE=$(du -sh "$ZIP_OUTPUT" | cut -f1)

echo "=========================================================="
echo "✅ ${APP_NAME} v${APP_VERSION} Build & Installer Packaging Complete!"
echo "   Application  : $APP_BUNDLE ($APP_SIZE | Main: $BIN_SIZE, FinderExt: $EXT_SIZE)"
echo "   PKG Installer: $PKG_OUTPUT ($PKG_SIZE)"
echo "   ZIP Archive  : $ZIP_OUTPUT ($ZIP_SIZE)"
echo "=========================================================="
