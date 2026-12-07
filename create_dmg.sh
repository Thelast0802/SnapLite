#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "=========================================="
echo "📦 Building SnapLite Distribution Installer"
echo "=========================================="

# 1. Compile fresh application bundle
./build_app.sh

APP_BUNDLE="build/SnapLite.app"
DMG_ROOT="build/dmg_root"
DMG_OUTPUT="build/SnapLite-Installer.dmg"
DESKTOP_OUTPUT="${HOME}/Desktop/SnapLite-Installer.dmg"

echo "==> 1. Preparing DMG staging directory..."
rm -rf "$DMG_ROOT" "$DMG_OUTPUT"
mkdir -p "$DMG_ROOT"

# Copy App Bundle
echo "==> 2. Copying SnapLite.app to installer root..."
cp -R "$APP_BUNDLE" "$DMG_ROOT/SnapLite.app"

# Create /Applications symlink
echo "==> 3. Creating Applications symlink..."
ln -s /Applications "$DMG_ROOT/Applications"

# Add User Guide / Instructions
echo "==> 4. Writing installation guide..."
cat << 'EOF' > "$DMG_ROOT/使用说明.txt"
==================================================
SnapLite - macOS 原生轻量截屏、离线 OCR 与划词翻译利器
==================================================

【安装方法】
按住左侧的「SnapLite」图标，拖拽放入右侧的「Applications」文件夹即可完成安装。

【首次启动与权限说明】
1. 双击启动 SnapLite，软件将自动弹出「欢迎与权限引导向导」。
2. 请按提示开启以下两项系统权限：
   • 屏幕录制权限：用于屏幕划定区域截取与本地离线 Vision OCR 识别。
   • 辅助功能权限：用于在任意应用中划词时自动浮出翻译与 AI 提问按钮。
3. 若系统设置列表中未自动列出 SnapLite，可点击向导中的「物理拖拽浮窗」或直接按住图标拖入设置列表即可一键完成授权！

【默认快捷键】
• 截屏 / OCR / 翻译：⌥A (Option + A)
• 全局划词浮窗：在任意软件中鼠标划选文字即可自动弹出

==================================================
祝您使用愉快！
EOF

# Copy volume icon if available
if [ -f "Resources/AppIcon.icns" ]; then
    cp Resources/AppIcon.icns "$DMG_ROOT/.VolumeIcon.icns" 2>/dev/null || true
fi

# 5. Create compressed DMG
echo "==> 5. Creating compressed DMG image..."
hdiutil create \
  -volname "SnapLite" \
  -srcfolder "$DMG_ROOT" \
  -ov \
  -format UDZO \
  "$DMG_OUTPUT"

# Clean staging directory
rm -rf "$DMG_ROOT"

# Copy to Desktop for user convenience
echo "==> 6. Copying installer to Desktop..."
cp "$DMG_OUTPUT" "$DESKTOP_OUTPUT"

DMG_SIZE=$(du -sh "$DMG_OUTPUT" | cut -f1)

echo "=========================================="
echo "🎉 DMG Packaging Complete!"
echo "   Output: $DMG_OUTPUT"
echo "   Desktop: $DESKTOP_OUTPUT"
echo "   File Size: $DMG_SIZE"
echo "=========================================="
