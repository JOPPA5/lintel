#!/bin/bash
# Builds Lintel.app into ./build.
#   --run      restart it from ./build
#   --install  copy it to /Applications and start it from there (needed for login item + hook)
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/Lintel.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Lintel "$APP/Contents/MacOS/Lintel"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Lintel</string>
  <key>CFBundleIdentifier</key><string>local.lintel</string>
  <key>CFBundleExecutable</key><string>Lintel</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Lintel creates a note in Notes when you move one there.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "built $APP"

case "${1:-}" in
  --run)
    pkill -x Lintel 2>/dev/null || true
    open "$APP" ;;
  --install)
    pkill -x Lintel 2>/dev/null || true
    rm -rf /Applications/Lintel.app
    cp -R "$APP" /Applications/Lintel.app
    open /Applications/Lintel.app
    echo "installed /Applications/Lintel.app" ;;
esac
