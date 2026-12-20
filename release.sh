#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="KeyCove"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist" 2>/dev/null || echo '1.0.0')"
DIST_DIR="$ROOT/dist"
DMG_NAME="${APP_NAME}-v${VERSION}-macOS-universal.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
SHA_PATH="${DMG_PATH}.sha256"

echo "==> 1/3 构建 Universal Binary (Apple Silicon + Intel)..."
UNIVERSAL=1 bash "$ROOT/build.sh"

echo "==> 2/3 打包 DMG 安装镜像 ($DMG_NAME)..."
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$ROOT/$APP_NAME.app" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH" "$SHA_PATH"

hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

echo "==> 3/3 生成 SHA-256 校验文件..."
(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "$(basename "$SHA_PATH")")

echo ""
echo "发布包已就绪:"
echo "  架构: $(lipo -info "$ROOT/$APP_NAME.app/Contents/MacOS/$APP_NAME")"
echo "  镜像: $DMG_PATH"
echo "  校验: $(cat "$SHA_PATH")"
echo ""
echo "可将以上两个文件直接上传至 GitHub Releases。"
