#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Waits until the emulator has finished starting.
: "${ANDROID_SDK_ROOT:?set ANDROID_SDK_ROOT to your Android SDK}"
ADB="$ANDROID_SDK_ROOT/platform-tools/adb"; SERIAL="${SERIAL:-emulator-5580}"
for _ in $(seq 1 100); do
  [ "$("$ADB" -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && { sleep 6; echo "emulator ready"; exit 0; }
  sleep 3
done
echo "the emulator did not start" >&2; exit 1
