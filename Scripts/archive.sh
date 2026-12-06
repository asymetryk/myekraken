#!/bin/bash
set -euo pipefail
: "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM}"
: "${CODE_SIGN_IDENTITY:?Set CODE_SIGN_IDENTITY}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE for xcrun notarytool}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
command -v xcodebuild >/dev/null || { echo 'Install Xcode command-line tools: xcode-select --install' >&2; exit 1; }
ARCHIVE="$ROOT/build/MyEkraken.xcarchive"
EXPORT="$ROOT/build/export"
rm -rf "$ARCHIVE" "$EXPORT"
xcodebuild archive -project MyEkraken.xcodeproj -scheme MyEkraken -configuration Release -archivePath "$ARCHIVE" DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_IDENTITY="$CODE_SIGN_IDENTITY"
cat > "$ROOT/build/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>method</key><string>developer-id</string><key>teamID</key><string>$DEVELOPMENT_TEAM</string><key>signingStyle</key><string>automatic</string></dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" -exportOptionsPlist "$ROOT/build/ExportOptions.plist"
APP="$EXPORT/MyEkraken.app"
ZIP="$ROOT/build/MyEkraken.zip"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
