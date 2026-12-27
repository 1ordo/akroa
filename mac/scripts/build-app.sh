#!/bin/bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Builds the app bundle from the Swift package.
# Name, bundle id, version and signing identity all come from app.config.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
source ./app.config

CONFIGURATION="${1:-release}"
OUT="build/${APP_NAME}.app"

swift build -c "$CONFIGURATION" --product MenuBarApp
BIN="$(swift build -c "$CONFIGURATION" --show-bin-path)/MenuBarApp"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/${APP_NAME}"
cp Resources/AppIcon.icns "$OUT/Contents/Resources/AppIcon.icns"
# The MIT projects this app learned from ask that their notices travel with every copy.
cp LICENSE NOTICE THIRD_PARTY_NOTICES.md "$OUT/Contents/Resources/"

cat > "$OUT/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
    <key>CFBundleVersion</key><string>${APP_VERSION}</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.4</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Sound file</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>public.audio</string></array>
        </dict>
    </array>
    <key>NSMicrophoneUsageDescription</key>
    <string>${APP_NAME} records your microphone while its button is on, and at no other time.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>${APP_NAME} records the sound of the call apps on your list while its button is on. It never listens to the whole Mac.</string>
</dict>
</plist>
EOF

if [ "${SIGN_IDENTITY}" = "-" ]; then
    # Ad hoc: fine on this Mac, but macOS asks for permissions again after each rebuild.
    codesign --force --sign - --entitlements Resources/app.entitlements "$OUT"
else
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
        --entitlements Resources/app.entitlements "$OUT"
fi

echo "Built $OUT"
