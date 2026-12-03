#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="BugClip"
BUNDLE_ID="local.bugclip.app"
INSTALL_PATH="/Applications/${APP_NAME}.app"
CLI_LINK="${HOME}/.local/bin/bugclip"
LAUNCH_AGENT="${HOME}/Library/LaunchAgents/${BUNDLE_ID}.plist"

cd "$ROOT_DIR"

echo "Building ${APP_NAME} (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "Generating AppIcon.icns..."
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func drawIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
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

    let rect = NSRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.22, yRadius: s * 0.22)

    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.24, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.11, alpha: 1.0)
    )!
    grad.draw(in: bgPath, angle: -90)

    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    bgPath.lineWidth = max(1, s * 0.015)
    bgPath.stroke()

    // Outer white ring
    let ringInset = s * 0.25
    let ringRect = rect.insetBy(dx: ringInset, dy: ringInset)
    let ringPath = NSBezierPath(ovalIn: ringRect)
    NSColor(calibratedWhite: 0.96, alpha: 0.95).setStroke()
    ringPath.lineWidth = max(1.5, s * 0.055)
    ringPath.stroke()

    // Inner red record dot
    let dotInset = s * 0.36
    let dotRect = rect.insetBy(dx: dotInset, dy: dotInset)
    let dotPath = NSBezierPath(ovalIn: dotRect)
    NSColor(calibratedRed: 0.94, green: 0.27, blue: 0.27, alpha: 1.0).setFill()
    dotPath.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let pairs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]
var cache: [Int: Data] = [:]
for (sz, name) in pairs {
    let data = cache[sz] ?? drawIcon(size: sz)
    cache[sz] = data
    try! data.write(to: outDir.appendingPathComponent(name))
}
SWIFT

echo "Bundling ${INSTALL_PATH}..."
launchctl bootout "gui/$(id -u)/${BUNDLE_ID}" 2>/dev/null || true
pkill -x "${APP_NAME}" 2>/dev/null || true
sleep 0.3

rm -rf "$INSTALL_PATH"
mkdir -p "${INSTALL_PATH}/Contents/MacOS" "${INSTALL_PATH}/Contents/Resources"

cp "$BIN_PATH" "${INSTALL_PATH}/Contents/MacOS/${APP_NAME}"
chmod +x "${INSTALL_PATH}/Contents/MacOS/${APP_NAME}"
iconutil -c icns "$ICONSET_DIR" -o "${INSTALL_PATH}/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET_DIR")"

cat > "${INSTALL_PATH}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSScreenCaptureUsageDescription</key>
  <string>BugClip records your screen to extract frames showing UI bugs.</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
</dict>
</plist>
EOF

echo "Ad-hoc signing ${INSTALL_PATH}..."
codesign --force --deep --sign - "$INSTALL_PATH"

echo "Linking CLI at ${CLI_LINK}..."
mkdir -p "$(dirname "$CLI_LINK")"
ln -sf "${INSTALL_PATH}/Contents/MacOS/${APP_NAME}" "$CLI_LINK"

echo "Installing LaunchAgent at ${LAUNCH_AGENT}..."
mkdir -p "$(dirname "$LAUNCH_AGENT")"
cat > "$LAUNCH_AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${BUNDLE_ID}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-a</string>
    <string>${INSTALL_PATH}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
</dict>
</plist>
EOF

launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT" 2>/dev/null || open -a "$INSTALL_PATH"
sleep 0.8

echo "Installed and running:"
pgrep -fl "${APP_NAME}" || true
