#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Rockstar"
BINARY_NAME="PocketPod"
APP_BUNDLE="${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
BUNDLE_ID="com.rockstar.app"

echo "Building ${APP_NAME} (release, arm64)..."
swift build -c release --arch arm64

BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/${BINARY_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: Built binary not found at ${BIN_PATH}" >&2
    exit 1
fi

echo "Packaging ${APP_BUNDLE}..."
rm -rf PocketPod.app "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cat > "${CONTENTS_DIR}/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Rockstar</string>
    <key>CFBundleExecutable</key>
    <string>Rockstar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.rockstar.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Rockstar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Rockstar uses Apple Events to control playback, track info, and seeking in Spotify, Apple Music, and YouTube browser tabs.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Rockstar uses the microphone for push-to-talk voice media commands when holding Fn / Globe.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Rockstar uses on-device speech recognition to parse voice media commands.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.rockstar.app</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>rockstar</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "Generating AppIcon.icns..."
ICON_WORK_DIR=".build/icon_tmp"
ICONSET_DIR="${ICON_WORK_DIR}/AppIcon.iconset"
BASE_PNG="${ICON_WORK_DIR}/AppIcon-1024.png"
ICON_SWIFT="${ICON_WORK_DIR}/gen_icon.swift"
rm -rf "${ICON_WORK_DIR}"
mkdir -p "${ICONSET_DIR}"

cat > "${ICON_SWIFT}" << 'SWIFT_EOF'
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments[1]
let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: size * 4,
    space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    exit(1)
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func addRoundedRect(_ ctx: CGContext, rect: CGRect, radius: CGFloat) {
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(path)
}

// 1. 1024x1024 macOS Squircle (inset 48px on each side, cornerRadius: 228)
let squircleRect = CGRect(x: 48, y: 48, width: 928, height: 928)
let squircleRadius: CGFloat = 228

// Soft downward ambient drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: color(0, 0, 0, 0.52))
addRoundedRect(ctx, rect: squircleRect, radius: squircleRadius)
ctx.setFillColor(color(24, 25, 28))
ctx.fillPath()
ctx.restoreGState()

// Matte-black anodized metallic top-down gradient (#26282C -> #121316)
ctx.saveGState()
addRoundedRect(ctx, rect: squircleRect, radius: squircleRadius)
ctx.clip()
let bodyGrad = CGGradient(
    colorsSpace: cs,
    colors: [color(0x26, 0x28, 0x2C), color(0x12, 0x13, 0x16)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawLinearGradient(
    bodyGrad,
    start: CGPoint(x: squircleRect.midX, y: squircleRect.maxY),
    end: CGPoint(x: squircleRect.midX, y: squircleRect.minY),
    options: []
)

// Crisp 2px top-edge specular rim highlight (white at 16% opacity)
let topRimGrad = CGGradient(
    colorsSpace: cs,
    colors: [color(255, 255, 255, 0.16), color(255, 255, 255, 0.0)] as CFArray,
    locations: [0.0, 0.35]
)!
addRoundedRect(ctx, rect: squircleRect.insetBy(dx: 1, dy: 1), radius: squircleRadius - 1)
ctx.setLineWidth(2)
ctx.replacePathWithStrokedPath()
ctx.clip()
ctx.drawLinearGradient(
    topRimGrad,
    start: CGPoint(x: squircleRect.midX, y: squircleRect.maxY),
    end: CGPoint(x: squircleRect.midX, y: squircleRect.minY),
    options: []
)
ctx.restoreGState()

// 2. Centered Tactile Crimson-Red Click Wheel (diameter: 660px)
let wheelRect = CGRect(x: 512 - 330, y: 512 - 330, width: 660, height: 660)

// Outer groove shadow (black at 45% opacity)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 16, color: color(0, 0, 0, 0.45))
ctx.addEllipse(in: wheelRect)
ctx.setFillColor(color(0xA6, 0x14, 0x1D))
ctx.fillPath()
ctx.restoreGState()

// Rich radial crimson gradient (#D9232E -> #A6141D)
ctx.saveGState()
ctx.addEllipse(in: wheelRect)
ctx.clip()
let wheelGrad = CGGradient(
    colorsSpace: cs,
    colors: [color(0xD9, 0x23, 0x2E), color(0xA6, 0x14, 0x1D)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    wheelGrad,
    startCenter: CGPoint(x: 512, y: 542),
    startRadius: 40,
    endCenter: CGPoint(x: 512, y: 512),
    endRadius: 330,
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)

// Subtle inner rim highlight
ctx.addEllipse(in: wheelRect.insetBy(dx: 1.5, dy: 1.5))
ctx.setStrokeColor(color(255, 255, 255, 0.16))
ctx.setLineWidth(2.5)
ctx.strokePath()
ctx.restoreGState()

// 3. Recessed Matte-Black Center Button (diameter: 230px, #16171A -> #222428 concave)
let centerRect = CGRect(x: 512 - 115, y: 512 - 115, width: 230, height: 230)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: color(0, 0, 0, 0.48))
ctx.addEllipse(in: centerRect)
ctx.setFillColor(color(0x16, 0x17, 0x1A))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addEllipse(in: centerRect)
ctx.clip()
let centerGrad = CGGradient(
    colorsSpace: cs,
    colors: [color(0x16, 0x17, 0x1A), color(0x22, 0x24, 0x28)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawLinearGradient(
    centerGrad,
    start: CGPoint(x: centerRect.midX, y: centerRect.maxY),
    end: CGPoint(x: centerRect.midX, y: centerRect.minY),
    options: []
)
ctx.restoreGState()

// Crisp 1.5px inner bevel ring
ctx.addEllipse(in: centerRect.insetBy(dx: 1.5, dy: 1.5))
ctx.setStrokeColor(color(255, 255, 255, 0.12))
ctx.setLineWidth(1.5)
ctx.strokePath()

// 4. Crisp White (#F5F5F7, 85% opacity) Minimal Hardware Markings
let markColor = color(0xF5, 0xF5, 0xF7, 0.85)
let nsMarkColor = NSColor(srgbRed: 0xF5 / 255.0, green: 0xF5 / 255.0, blue: 0xF7 / 255.0, alpha: 0.85)

// MENU at top in clean bold sans-serif
NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = nsCtx
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 38, weight: .bold),
    .foregroundColor: nsMarkColor,
    .kern: 2.5
]
let menuStr = NSAttributedString(string: "MENU", attributes: attrs)
let menuSize = menuStr.size()
menuStr.draw(at: NSPoint(x: 512 - menuSize.width / 2.0, y: 512 + 222 - menuSize.height / 2.0))
NSGraphicsContext.restoreGraphicsState()

// Helper for crisp triangles
func drawTriangle(_ ctx: CGContext, p1: CGPoint, p2: CGPoint, p3: CGPoint) {
    ctx.beginPath()
    ctx.move(to: p1)
    ctx.addLine(to: p2)
    ctx.addLine(to: p3)
    ctx.closePath()
    ctx.fillPath()
}

ctx.setFillColor(markColor)

// Left |<< (centered around x = 512 - 222 = 290, y = 512)
let lx: CGFloat = 290
let ly: CGFloat = 512
ctx.fill(CGRect(x: lx - 22, y: ly - 13, width: 5, height: 26))
drawTriangle(ctx, p1: CGPoint(x: lx - 16, y: ly), p2: CGPoint(x: lx + 3, y: ly + 13), p3: CGPoint(x: lx + 3, y: ly - 13))
drawTriangle(ctx, p1: CGPoint(x: lx + 3, y: ly), p2: CGPoint(x: lx + 22, y: ly + 13), p3: CGPoint(x: lx + 22, y: ly - 13))

// Right >>| (centered around x = 512 + 222 = 734, y = 512)
let rx: CGFloat = 734
let ry: CGFloat = 512
drawTriangle(ctx, p1: CGPoint(x: rx - 22, y: ry + 13), p2: CGPoint(x: rx - 22, y: ry - 13), p3: CGPoint(x: rx - 3, y: ry))
drawTriangle(ctx, p1: CGPoint(x: rx - 3, y: ry + 13), p2: CGPoint(x: rx - 3, y: ry - 13), p3: CGPoint(x: rx + 16, y: ry))
ctx.fill(CGRect(x: rx + 17, y: ry - 13, width: 5, height: 26))

// Bottom >/|| (centered around x = 512, y = 512 - 222 = 290)
let bx: CGFloat = 512
let by: CGFloat = 290
drawTriangle(ctx, p1: CGPoint(x: bx - 22, y: by + 13), p2: CGPoint(x: bx - 22, y: by - 13), p3: CGPoint(x: bx - 1, y: by))
ctx.fill(CGRect(x: bx + 5, y: by - 12, width: 6, height: 24))
ctx.fill(CGRect(x: bx + 16, y: by - 12, width: 6, height: 24))

guard let cgImage = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else { exit(1) }
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT_EOF

swift "${ICON_SWIFT}" "${BASE_PNG}"

sips -z 16 16     "${BASE_PNG}" --out "${ICONSET_DIR}/icon_16x16.png"      >/dev/null
sips -z 32 32     "${BASE_PNG}" --out "${ICONSET_DIR}/icon_16x16@2x.png"   >/dev/null
sips -z 32 32     "${BASE_PNG}" --out "${ICONSET_DIR}/icon_32x32.png"      >/dev/null
sips -z 64 64     "${BASE_PNG}" --out "${ICONSET_DIR}/icon_32x32@2x.png"   >/dev/null
sips -z 128 128   "${BASE_PNG}" --out "${ICONSET_DIR}/icon_128x128.png"    >/dev/null
sips -z 256 256   "${BASE_PNG}" --out "${ICONSET_DIR}/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "${BASE_PNG}" --out "${ICONSET_DIR}/icon_256x256.png"    >/dev/null
sips -z 512 512   "${BASE_PNG}" --out "${ICONSET_DIR}/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "${BASE_PNG}" --out "${ICONSET_DIR}/icon_512x512.png"    >/dev/null
cp "${BASE_PNG}" "${ICONSET_DIR}/icon_512x512@2x.png"

iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "${ICON_WORK_DIR}"

# Sign with local "PocketPod Dev" certificate so macOS TCC permissions persist across rebuilds
codesign --force --deep --sign "PocketPod Dev" --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
touch "${APP_BUNDLE}"

echo "Successfully packaged ${APP_BUNDLE}"
