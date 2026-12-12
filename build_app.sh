#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="SiliconPulse"
APP_BUNDLE="${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "[1/4] Building ${APP_NAME} (Release -O)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"

echo "[2/4] Assembling ${APP_BUNDLE}..."
STAGE_DIR="$(mktemp -d /tmp/siliconpulse_stage.XXXXXX)"
trap 'rm -rf "${STAGE_DIR}"' EXIT
STAGE_APP="${STAGE_DIR}/${APP_BUNDLE}"
STAGE_CONTENTS="${STAGE_APP}/Contents"
STAGE_MACOS="${STAGE_CONTENTS}/MacOS"
STAGE_RESOURCES="${STAGE_CONTENTS}/Resources"

mkdir -p "${STAGE_MACOS}" "${STAGE_RESOURCES}"
cp "${BIN_PATH}" "${STAGE_MACOS}/${APP_NAME}"
chmod +x "${STAGE_MACOS}/${APP_NAME}"

# Generate sleek vector app icon via Swift CoreGraphics
swift - <<'EOF'
import AppKit

let iconsetPath = "/tmp/SiliconPulse.iconset"
try? FileManager.default.removeItem(atPath: iconsetPath)
try FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

let sizes: [(Int, String)] = [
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

for (px, filename) in sizes {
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
    let s = CGFloat(px)
    let rect = NSRect(x: s * 0.06, y: s * 0.06, width: s * 0.88, height: s * 0.88)
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: s * 0.21, yRadius: s * 0.21)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.14, alpha: 1.0),
        NSColor(calibratedRed: 0.09, green: 0.15, blue: 0.25, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: -45)

    NSColor(calibratedRed: 0.14, green: 0.83, blue: 0.98, alpha: 0.55).setStroke()
    bgPath.lineWidth = max(1, s * 0.018)
    bgPath.stroke()

    // Draw cyber pulse waveform + core bars
    let barCount = 6
    let barAreaW = s * 0.62
    let startX = s * 0.19
    let heights: [CGFloat] = [0.24, 0.42, 0.58, 0.36, 0.50, 0.30]
    let bw = barAreaW / CGFloat(barCount * 2 - 1)
    for i in 0..<barCount {
        let bx = startX + CGFloat(i * 2) * bw
        let bh = s * heights[i]
        let col = i < 2
            ? NSColor(calibratedRed: 0.14, green: 0.83, blue: 0.98, alpha: 0.92)
            : NSColor(calibratedRed: 0.21, green: 0.88, blue: 0.52, alpha: 0.90)
        col.setFill()
        NSBezierPath(roundedRect: NSRect(x: bx, y: s * 0.18, width: bw, height: bh), xRadius: bw * 0.35, yRadius: bw * 0.35).fill()
    }

    let wave = NSBezierPath()
    wave.move(to: NSPoint(x: s * 0.16, y: s * 0.62))
    wave.line(to: NSPoint(x: s * 0.34, y: s * 0.62))
    wave.line(to: NSPoint(x: s * 0.43, y: s * 0.80))
    wave.line(to: NSPoint(x: s * 0.53, y: s * 0.46))
    wave.line(to: NSPoint(x: s * 0.62, y: s * 0.72))
    wave.line(to: NSPoint(x: s * 0.70, y: s * 0.62))
    wave.line(to: NSPoint(x: s * 0.84, y: s * 0.62))
    wave.lineWidth = max(1.5, s * 0.038)
    wave.lineCapStyle = .round
    wave.lineJoinStyle = .round
    NSColor(calibratedRed: 1.0, green: 0.73, blue: 0.20, alpha: 1.0).setStroke()
    wave.stroke()

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(filename)"))
    }
}
EOF

iconutil -c icns /tmp/SiliconPulse.iconset -o "${STAGE_RESOURCES}/AppIcon.icns"
rm -rf /tmp/SiliconPulse.iconset

cat > "${STAGE_CONTENTS}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>SiliconPulse</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.haoming.siliconpulse</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "[3/4] Ad-hoc signing ${APP_BUNDLE}..."
find "${STAGE_APP}" -name ".DS_Store" -delete || true
xattr -cr "${STAGE_APP}"
COPYFILE_DISABLE=1 codesign --force --deep --sign - "${STAGE_APP}"

rm -rf "${APP_BUNDLE}"
ditto --noextattr "${STAGE_APP}" "${APP_BUNDLE}"

echo "[4/4] Done -> $(pwd)/${APP_BUNDLE}"
