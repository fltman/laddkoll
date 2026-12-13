#!/bin/bash
# A downloadable, notarized Laddkoll: dist/Laddkoll-<version>.zip (+ .sha256).
#
# Uses the account signed in under Xcode › Settings › Accounts (team V783A2L763); no password here.
# 1. Archive with Developer ID and hardened runtime (project from project.yml via xcodegen).
# 2. xcodebuild -exportArchive with destination "upload" sends the app to Apple's notary service.
# 3. xcodebuild -exportNotarizedApp fetches it with the ticket stapled once Apple is done.
# 4. Check (stapler, codesign, Gatekeeper) and zip. A stapled app in a zip needs no notarizing of its own.
# --fetch: the archive is already uploaded; just wait for Apple, fetch, check and pack.
set -euo pipefail
cd "$(dirname "$0")/.."
FETCH=0; [ "${1:-}" = "--fetch" ] && FETCH=1

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEAM=V783A2L763
RELEASE=build/release
ARCHIVE="$RELEASE/Laddkoll.xcarchive"

if [ "$FETCH" = 0 ]; then
  xcodegen generate --quiet
  rm -rf "$RELEASE"; mkdir -p "$RELEASE" dist

  echo "→ archiving"
  xcodebuild -project Laddkoll.xcodeproj -scheme Laddkoll -configuration Release \
      -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
      CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Manual \
      -quiet archive
fi
IN_ARCHIVE="$ARCHIVE/Products/Applications/Laddkoll.app"
VERSION=$(plutil -extract CFBundleShortVersionString raw "$IN_ARCHIVE/Contents/Info.plist")
BUILD=$(plutil -extract CFBundleVersion raw "$IN_ARCHIVE/Contents/Info.plist")

if [ "$FETCH" = 0 ]; then
  cat > "$RELEASE/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
</dict></plist>
PLIST

  echo "→ sending $VERSION ($BUILD) to Apple's notary service with Xcode's account"
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$RELEASE/ExportOptions.plist" \
      -exportPath "$RELEASE/uploaded" -allowProvisioningUpdates
fi

echo "→ waiting for Apple (usually a few minutes)"
for i in $(seq 1 60); do
  if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$RELEASE/notarized" >"$RELEASE/fetch.log" 2>&1; then
    break
  fi
  [ "$i" = 60 ] && { echo "✗ notarization not done after 30 min:"; tail -5 "$RELEASE/fetch.log"; exit 1; }
  /bin/sleep 30
done

APP="$RELEASE/notarized/Laddkoll.app"
echo "→ checking"
xcrun stapler validate "$APP"
codesign --verify --deep --strict "$APP"
spctl --assess --type execute -vv "$APP" 2>&1 | tee "$RELEASE/gatekeeper.log"
grep -q 'Notarized Developer ID' "$RELEASE/gatekeeper.log" || { echo "✗ Gatekeeper does not see the app as notarized"; exit 1; }

ZIP="dist/Laddkoll-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd dist && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
echo "✓ notarized and stapled: $ZIP"
