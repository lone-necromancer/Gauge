#!/usr/bin/env bash
# Builds Gauge.app into ./build.
# Usage: scripts/build_app.sh [debug|release]
#   UNIVERSAL=1  build for Apple Silicon and Intel
#   ZIP=1        also write build/Gauge.zip (what releases ship)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Gauge.app"
VERSION="${GAUGE_VERSION:-$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.1.0}"
ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi

# Use full Xcode when it's installed (the Command Line Tools alone can't build SwiftUI apps with SwiftPM).
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

cd "$ROOT"
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/Gauge"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Gauge"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Gauge</string>
  <key>CFBundleDisplayName</key><string>Gauge</string>
  <key>CFBundleIdentifier</key><string>com.gauge.monitor</string>
  <key>CFBundleExecutable</key><string>Gauge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>Gauge lists and closes browser tabs and windows you choose.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Gauge"), v$VERSION)"

if [[ "${ZIP:-0}" == "1" ]]; then
  rm -f "$ROOT/build/Gauge.zip"
  ditto -c -k --keepParent "$APP" "$ROOT/build/Gauge.zip"
  echo "Zipped $ROOT/build/Gauge.zip"
fi
