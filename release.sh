#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="KeyCove"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist" 2>/dev/null || echo '1.0.0')"
DIST_DIR="$ROOT/dist"
DMG_NAME="${APP_NAME}-v${VERSION}-macOS-universal.dmg"
ZIP_NAME="${APP_NAME}-v${VERSION}-macOS-universal.zip"
DMG_PATH="$DIST_DIR/$DMG_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
SHA_PATH="${DMG_PATH}.sha256"

echo "==> 1/3 构建 Universal Binary (Apple Silicon + Intel)..."
UNIVERSAL=1 bash "$ROOT/build.sh"

echo "==> 2/3 打包 DMG 与 ZIP 安装包..."
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$ROOT/$APP_NAME.app" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH" "$ZIP_PATH" "$SHA_PATH"

hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

ditto -c -k --sequesterRsrc --keepParent "$ROOT/$APP_NAME.app" "$ZIP_PATH"

echo "==> 3/3 生成 SHA-256 校验文件..."
(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > "$(basename "$SHA_PATH")")

echo ""
echo "发布包已就绪:"
echo "  架构: $(lipo -info "$ROOT/$APP_NAME.app/Contents/MacOS/$APP_NAME")"
echo "  镜像: $DMG_PATH"
echo "  压缩: $ZIP_PATH"
echo "  校验:"
sed 's/^/    /' "$SHA_PATH"
echo ""
echo "可将以上文件直接上传至 GitHub Releases。"
