#!/bin/bash
# SPDX-License-Identifier: LicenseRef-Akroa
# A check with real sound, using generated tones only. The microphone is never
# opened, and what is captured is deleted when the check ends.
#
# Two small apps each play a quiet tone for a few seconds: one is on the
# allowed list, the other is not. The app's own capture code records the app
# track, and the result shows by frequency which tone is in it.
#
#   ./scripts/sound-check.sh            tones only, both ways round
#   ./scripts/sound-check.sh --music    one pass with only the allowed tone,
#                                       while your own music app is playing
#
# The first run makes macOS ask whether the app may record audio. Click Allow.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
source ./app.config

APP="build/${APP_NAME}.app"
[ -d "$APP" ] || ./scripts/build-app.sh

swift build -c release --product tone-player >/dev/null
TONE_BIN="$(swift build -c release --show-bin-path)/tone-player"

A_ID="dev.akroa.soundcheck.first"
B_ID="dev.akroa.soundcheck.second"
A_APP="build/Sound Check First.app"
B_APP="build/Sound Check Second.app"
A_HZ=880
B_HZ=1320

make_tone_app() { # path, bundle id
    rm -rf "$1"
    mkdir -p "$1/Contents/MacOS"
    cp "$TONE_BIN" "$1/Contents/MacOS/tone"
    cat > "$1/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$(basename "$1" .app)</string>
    <key>CFBundleExecutable</key><string>tone</string>
    <key>CFBundleIdentifier</key><string>$2</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
    codesign --force --sign - "$1" >/dev/null 2>&1
}
make_tone_app "$A_APP" "$A_ID"
make_tone_app "$B_APP" "$B_ID"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

wait_for() { # file, seconds
    local n=0
    while [ ! -e "$1" ] && [ "$n" -lt "$(( $2 * 5 ))" ]; do sleep 0.2; n=$((n + 1)); done
    [ -e "$1" ]
}

run_pass() { # label, allowed id, "both" or "allowed-only"
    local out="$WORK/result-$1.json" ready="$WORK/ready-$1"
    echo
    echo "== $1: allowed app is $2 =="
    open -n "$APP" --args --sound-check --allow "$2" --seconds 8 --wait 150 \
        --frequencies "$A_HZ,$B_HZ" --out "$out" --ready "$ready"
    if ! wait_for "$ready" 160; then
        if [ -e "$out" ]; then cat "$out"; echo; fi
        echo "The app did not start capturing. If macOS asked for permission, click Allow and run this again."
        return 1
    fi
    sleep 1
    if [ "$3" = "both" ] || [ "$2" = "$A_ID" ]; then open -n "$A_APP" --args "$A_HZ" 5 0.1; fi
    if [ "$3" = "both" ] || [ "$2" = "$B_ID" ]; then open -n "$B_APP" --args "$B_HZ" 5 0.1; fi
    wait_for "$out" 30 || { echo "No result came back."; return 1; }
    cat "$out"
    echo
}

if [ "${1:-}" = "--music" ]; then
    echo "Play something in your music app now. Only the ${A_HZ} Hz tone should be in the track."
    run_pass "with-music" "$A_ID" "allowed-only"
    echo "Read it like this: tone_dbfs for ${A_HZ} should be near -20. everything_else_dbfs is"
    echo "all other sound in the app track. If your music had been captured it would sit well above -60."
else
    run_pass "first-allowed" "$A_ID" "both"
    run_pass "second-allowed" "$B_ID" "both"
    echo "Read it like this: First plays ${A_HZ} Hz, Second plays ${B_HZ} Hz, both at once, both times."
    echo "In each pass only the allowed app's tone should be near -20 dBFS. The other should be near silence."
fi
