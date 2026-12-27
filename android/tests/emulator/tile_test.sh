#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# The quick settings tile: a tap opens the app and records nothing, and while a recording
# runs a tap stops it.
#   tests/emulator/tile_test.sh
# No sound is injected.
#
# Why the tile only opens the app: on Android 15 a microphone service started from a tile
# tap, with the app off screen, is refused with a SecurityException at startForeground().
set -u
. "$(dirname "$0")/lib.sh" || exit 1
TILE="$APP_ID/app.akroa.quick.AkroaTile"
FAILS=0; fail() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }
front() { adb_ shell dumpsys activity activities | grep -m1 topResumedActivity | grep -c "$APP_ID/app.akroa.MainActivity"; }
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; keep_zeros on; keep_all on
adb_ shell cmd statusbar add-tile "$TILE"; sleep 2
adb_ shell input keyevent KEYCODE_HOME; sleep 1
watch_start || exit 1

adb_ shell cmd statusbar click-tile "$TILE"; sleep 4
recording_now && fail "a tile tap started a recording" || echo "idle tap: nothing was recorded"
[ "$(front)" = 1 ] && echo "idle tap: the app opened" || fail "the app did not open"

ui tap "Start recording" || fail "could not press the button"
sleep 5; adb_ shell input keyevent KEYCODE_HOME; sleep 1
recording_now || fail "not recording before the second tap"
adb_ shell cmd statusbar click-tile "$TILE"; sleep 3
recording_now && fail "a tile tap did not stop the recording" || echo "tap while recording: stopped"
rec_cat "$(newest json)" | grep -E '"(duration_ms|ended_reason)"'

adb_ shell am force-stop "$APP_ID"; watch_stop || FAILS=$((FAILS + 1))
adb_ shell cmd statusbar collapse; rec_wipe; keep_zeros off; keep_all off
[ $FAILS = 0 ] && echo "PASS: the tile opens the app when idle and stops a running recording" || exit 1
