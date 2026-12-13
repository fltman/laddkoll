#!/bin/sh
# Builds build/Laddkoll.app (a menu bar app with no Dock icon) and starts it.
set -e
cd "$(dirname "$0")"

swift build -c release

APP=build/Laddkoll.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Laddkoll "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Laddkoll</string>
  <key>CFBundleIdentifier</key><string>com.bjarby.laddkoll</string>
  <key>CFBundleExecutable</key><string>Laddkoll</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force -s - "$APP"

if [ "$1" != "--no-open" ]; then
  pkill -x Laddkoll 2>/dev/null || true
  open "$APP"
fi
echo "Klar: $APP"
