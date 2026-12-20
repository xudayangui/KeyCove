#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="KeyCove"
OUT_APP="$ROOT/$APP_NAME.app"
SIGN_ID="${CODESIGN_IDENTITY:--}"
MIN_MACOS="${MIN_MACOS:-14.0}"
UNIVERSAL="${UNIVERSAL:-0}"

BUILD_TMP="$(mktemp -d)"
trap 'rm -rf "$BUILD_TMP"' EXIT
mkdir -p "$BUILD_TMP/module-cache"

SDK="$(xcrun --sdk macosx --show-sdk-path)"

CORE_SOURCES=(
  "$ROOT/Sources/Models/VaultModels.swift"
  "$ROOT/Sources/Core/CryptoEngine.swift"
  "$ROOT/Sources/Core/TOTPGenerator.swift"
  "$ROOT/Sources/Core/PasswordGenerator.swift"
  "$ROOT/Sources/Core/ImportParser.swift"
  "$ROOT/Sources/Core/PDFExporter.swift"
)

APP_SOURCES=(
  "${CORE_SOURCES[@]}"
  "$ROOT/Sources/Core/VaultStore.swift"
  "$ROOT/Sources/UI/VaultTheme.swift"
  "$ROOT/Sources/UI/LockScreenView.swift"
  "$ROOT/Sources/UI/BatchEditPane.swift"
  "$ROOT/Sources/UI/MainVaultView.swift"
  "$ROOT/Sources/UI/ItemEditorSheet.swift"
  "$ROOT/Sources/UI/ImportSheet.swift"
  "$ROOT/Sources/UI/SettingsSheet.swift"
  "$ROOT/Sources/UI/KeyCoveApp.swift"
)

FRAMEWORKS=(
  -framework AppKit
  -framework Combine
  -framework CoreImage
  -framework CryptoKit
  -framework Foundation
  -framework PDFKit
  -framework Security
  -framework SwiftUI
  -framework UniformTypeIdentifiers
)

echo "[1/4] 运行核心单元测试..."
xcrun swiftc -O -swift-version 5 -parse-as-library -sdk "$SDK" \
  -module-cache-path "$BUILD_TMP/module-cache" \
  "${FRAMEWORKS[@]}" "${CORE_SOURCES[@]}" "$ROOT/Tests/KeyCoveTests.swift" \
  -o "$BUILD_TMP/keycove-tests"
"$BUILD_TMP/keycove-tests"

echo "[2/4] 生成原生应用图标 (AppIcon.icns)..."
ICON_ICNS="$BUILD_TMP/AppIcon.icns"
swift -module-cache-path "$BUILD_TMP/module-cache" - "$ICON_ICNS" <<'SWIFT'
import AppKit
import Foundation

let outPath = CommandLine.arguments[1]
let entries: [(Int, String)] = [
    (16, "icp4"),
    (32, "icp5"),
    (64, "icp6"),
    (128, "ic07"),
    (256, "ic08"),
    (512, "ic09"),
    (1024, "ic10"),
]

var body = Data()

for (px, ostype) in entries {
    let size = NSSize(width: px, height: px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(origin: .zero, size: size)
    let inset = CGFloat(px) * 0.097
    let card = rect.insetBy(dx: inset, dy: inset)
    let radius = card.width * 0.225
    let cardPath = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.06, green: 0.34, blue: 0.82, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.10, green: 0.68, blue: 0.78, alpha: 1.0)
    )!
    gradient.draw(in: cardPath, angle: -52)

    // 顶部微高光内描边
    let highlightGrad = NSGradient(
        starting: NSColor.white.withAlphaComponent(0.30),
        ending: NSColor.white.withAlphaComponent(0.0)
    )!
    NSGraphicsContext.saveGraphicsState()
    cardPath.addClip()
    highlightGrad.draw(in: NSRect(x: card.minX, y: card.midY, width: card.width, height: card.height * 0.5), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    NSColor.white.withAlphaComponent(0.18).setStroke()
    cardPath.lineWidth = max(1.0, CGFloat(px) * 0.012)
    cardPath.stroke()

    // 盾牌轮廓（带柔和投影）
    let s = CGFloat(px)
    let shield = NSBezierPath()
    shield.move(to: NSPoint(x: s * 0.50, y: s * 0.77))
    shield.line(to: NSPoint(x: s * 0.72, y: s * 0.68))
    shield.curve(
        to: NSPoint(x: s * 0.50, y: s * 0.24),
        controlPoint1: NSPoint(x: s * 0.72, y: s * 0.44),
        controlPoint2: NSPoint(x: s * 0.62, y: s * 0.31)
    )
    shield.curve(
        to: NSPoint(x: s * 0.28, y: s * 0.68),
        controlPoint1: NSPoint(x: s * 0.38, y: s * 0.31),
        controlPoint2: NSPoint(x: s * 0.28, y: s * 0.44)
    )
    shield.close()

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.018)
    shadow.shadowBlurRadius = s * 0.035
    shadow.set()

    NSColor.white.withAlphaComponent(0.22).setFill()
    shield.fill()
    NSColor.white.withAlphaComponent(0.95).setStroke()
    shield.lineWidth = max(1.2, s * (px <= 32 ? 0.045 : 0.032))
    shield.stroke()

    // 中心锁孔
    let keyholeCircle = NSBezierPath(ovalIn: NSRect(x: s * 0.44, y: s * 0.50, width: s * 0.12, height: s * 0.12))
    NSColor.white.withAlphaComponent(0.98).setFill()
    keyholeCircle.fill()

    let stem = NSBezierPath(roundedRect: NSRect(x: s * 0.468, y: s * 0.37, width: s * 0.064, height: s * 0.16), xRadius: s * 0.024, yRadius: s * 0.024)
    stem.fill()

    NSGraphicsContext.restoreGraphicsState()

    let png = rep.representation(using: .png, properties: [:])!
    var chunkLen = UInt32(8 + png.count).bigEndian
    body.append(contentsOf: ostype.utf8)
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data("icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outPath))
SWIFT

echo "[3/4] 编译原生 SwiftUI 应用 ($APP_NAME)..."
if [[ "$UNIVERSAL" == "1" ]]; then
  echo "  -> 编译 arm64 (macOS $MIN_MACOS+)..."
  xcrun swiftc -O -swift-version 5 -parse-as-library -whole-module-optimization \
    -sdk "$SDK" -target "arm64-apple-macos$MIN_MACOS" \
    -module-cache-path "$BUILD_TMP/module-cache" \
    "${FRAMEWORKS[@]}" "${APP_SOURCES[@]}" \
    -o "$BUILD_TMP/$APP_NAME-arm64"

  echo "  -> 编译 x86_64 (macOS $MIN_MACOS+)..."
  xcrun swiftc -O -swift-version 5 -parse-as-library -whole-module-optimization \
    -sdk "$SDK" -target "x86_64-apple-macos$MIN_MACOS" \
    -module-cache-path "$BUILD_TMP/module-cache" \
    "${FRAMEWORKS[@]}" "${APP_SOURCES[@]}" \
    -o "$BUILD_TMP/$APP_NAME-x86_64"

  lipo -create "$BUILD_TMP/$APP_NAME-arm64" "$BUILD_TMP/$APP_NAME-x86_64" \
    -output "$BUILD_TMP/$APP_NAME"
else
  HOST_ARCH="$(uname -m)"
  xcrun swiftc -O -swift-version 5 -parse-as-library -whole-module-optimization \
    -sdk "$SDK" -target "${HOST_ARCH}-apple-macos$MIN_MACOS" \
    -module-cache-path "$BUILD_TMP/module-cache" \
    "${FRAMEWORKS[@]}" "${APP_SOURCES[@]}" \
    -o "$BUILD_TMP/$APP_NAME"
fi

echo "[4/4] 组装并签名 $APP_NAME.app..."
STAGE_APP="$BUILD_TMP/$APP_NAME.app"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
cp "$BUILD_TMP/$APP_NAME" "$STAGE_APP/Contents/MacOS/$APP_NAME"
chmod 755 "$STAGE_APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Info.plist" "$STAGE_APP/Contents/Info.plist"
cp "$ICON_ICNS" "$STAGE_APP/Contents/Resources/AppIcon.icns"

codesign --force --sign "$SIGN_ID" "$STAGE_APP"
codesign --verify --deep --strict "$STAGE_APP"

rm -rf "$OUT_APP"
mv "$STAGE_APP" "$OUT_APP"
echo "构建完成: $OUT_APP"
