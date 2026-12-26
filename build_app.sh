#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

echo "🔨 [1/4] 正在编译 Apple Silicon 原生 Release 二进制..."
swift build -c release

BIN_PATH="$ROOT_DIR/.build/release/CleanShotX"
APP_BUNDLE="$ROOT_DIR/CleanShot X.app"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/CleanShotX"
chmod +x "$APP_BUNDLE/Contents/MacOS/CleanShotX"

echo "🎨 [2/4] 正在矢量渲染 1024×1024 macOS 原生应用图标 (AppIcon.icns)..."
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" << 'SWIFT_ICON'
import AppKit
import Foundation

let iconsetPath = CommandLine.arguments[1]

func renderIcon(px: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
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
    ) else { return nil }
    let s = CGFloat(px)
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.06, green: 0.10, blue: 0.22, alpha: 1),
        NSColor(calibratedRed: 0.14, green: 0.36, blue: 0.92, alpha: 1),
        NSColor(calibratedRed: 0.06, green: 0.78, blue: 0.92, alpha: 1),
    ])
    squircle.addClip()
    bgGrad?.draw(in: rect, angle: -45)

    // 霓虹镜头光环
    let ringR = rect.width * 0.27
    let center = CGPoint(x: s / 2, y: s / 2)
    let outerRing = NSBezierPath(ovalIn: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
    NSColor.white.withAlphaComponent(0.95).setStroke()
    outerRing.lineWidth = max(2, s * 0.055)
    outerRing.stroke()

    let innerR = rect.width * 0.12
    let innerDot = NSBezierPath(ovalIn: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
    NSColor(calibratedRed: 0.22, green: 0.92, blue: 1.0, alpha: 1).setFill()
    innerDot.fill()

    // 四角截屏取景准星框
    let boxHalf = rect.width * 0.36
    let arm = rect.width * 0.11
    let cornerPath = NSBezierPath()
    cornerPath.lineWidth = max(2, s * 0.042)
    cornerPath.lineCapStyle = .round
    let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (-1, -1, 1, 1), (1, -1, -1, 1), (-1, 1, 1, -1), (1, 1, -1, -1)
    ]
    for (sx, sy, dx, dy) in corners {
        let cx = center.x + sx * boxHalf
        let cy = center.y + sy * boxHalf
        cornerPath.move(to: CGPoint(x: cx + dx * arm, y: cy))
        cornerPath.line(to: CGPoint(x: cx, y: cy))
        cornerPath.line(to: CGPoint(x: cx, y: cy + dy * arm))
    }
    NSColor.white.withAlphaComponent(0.92).setStroke()
    cornerPath.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]
for (sz, name) in specs {
    if let data = renderIcon(px: sz) {
        try data.write(to: URL(fileURLWithPath: iconsetPath).appendingPathComponent(name))
    }
}
SWIFT_ICON

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET_DIR")"

echo "📝 [3/4] 正在写入 Info.plist 与权限声明..."
cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>CleanShot X</string>
    <key>CFBundleExecutable</key>
    <string>CleanShotX</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.antigravity.cleanshotx.pro</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>CleanShot X</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>100</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>CleanShot X 需要屏幕录制权限以执行区域截屏、窗口截屏、滚动长截图、OCR 屏幕取字以及高清视频/GIF 录制。</string>
    <key>NSCameraUsageDescription</key>
    <string>CleanShot X 在录屏开启「摄像头画中画 (Facecam PiP)」时需要使用摄像头。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>CleanShot X 在屏幕录制讲解时可使用麦克风录制旁白音频。</string>
</dict>
</plist>
PLIST

echo "🔐 [4/4] 正在执行本地 Ad-hoc 代码签名..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "✅ 打包完成 -> $APP_BUNDLE"
