#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Installs the debug build on the emulator and walks the first-launch screens the way a
# person would: microphone, then notifications, then the battery check.
#   tests/emulator/onboard.sh [path-to-apk]
set -u
. "$(dirname "$0")/lib.sh" || exit 1
APK="${1:-$HERE/../../app/build/outputs/apk/debug/app-debug.apk}"
adb_ install -r "$APK" | tail -1
adb_ shell 'for s in 1 2 3 4 5; do cmd media_session volume --stream $s --set 0 >/dev/null 2>&1; done'
wake
launch; sleep 3
if ui has "Start recording"; then echo "already set up"; exit 0; fi
ui tap "Continue"; sleep 1
ui tap "Allow microphone"; sleep 1.5; ui tap "While using the app"; sleep 1.5
ui tap "Allow notifications"; sleep 1.5; ui tap "Allow"; sleep 1.5
ui tap "Done"; sleep 1.5
ui has "Start recording" && echo "PASS: set up, ready to record" || { echo "FAIL: did not reach the record button"; exit 1; }
