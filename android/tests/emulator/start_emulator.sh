#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Starts the test emulator hidden, with NO audio backend.
#
# "-audio none" keeps the emulator off the computer's speakers. It does NOT keep it off
# the microphone: see the three rules in inject_tone.py, which lib.sh enforces.
#
#   start_emulator.sh [avd-name] [--wipe]
: "${ANDROID_SDK_ROOT:?set ANDROID_SDK_ROOT to your Android SDK}"
AVD="${1:-akroa_test}"; WIPE=""
[ "${2:-}" = "--wipe" ] && WIPE="-wipe-data"
exec "$ANDROID_SDK_ROOT/emulator/emulator" -avd "$AVD" -no-window -no-snapshot -no-boot-anim \
  -port "${EMU_PORT:-5580}" -grpc "${EMU_GRPC:-8554}" -gpu swiftshader_indirect -audio none $WIPE
