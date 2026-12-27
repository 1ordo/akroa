#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Kill the app while it records. The next launch must find the recording, keep it and say so.
#   tests/emulator/force_stop_test.sh [seconds-before-the-kill]
# No sound is injected: the file holds the emulator's own quiet floor.
set -u
. "$(dirname "$0")/lib.sh" || exit 1
SECS="${1:-10}"
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; keep_zeros on; keep_all on; adb_ logcat -c; launch_unpaired; sleep 2
watch_start || exit 1
ui tap "Start recording" || { watch_stop; exit 1; }
sleep "$SECS"
BEFORE="$(adb_ shell "run-as $APP_ID stat -c %s $REC_DIR/$(newest aac)" | tr -d '\r')"
adb_ shell am force-stop "$APP_ID"
watch_stop || exit 1
sleep 1
echo "killed with $BEFORE bytes on disk; state before restart: $(rec_cat "$(newest json)" | grep -o '"state": "[a-z]*"')"
launch; sleep 3
MSG="$(ui dump | grep -i "recovered" | head -1)"
NOTE="$(adb_ shell dumpsys notification --noredact | grep -i -m1 "recovered")"
J="$(rec_cat "$(newest json)")"
echo "$J" | grep -E '"(duration_ms|ended_reason|state|recovered|bytes)"'
echo "on screen: ${MSG:-nothing}"; echo "notification: ${NOTE:-nothing}"
AFTER="$(adb_ shell "run-as $APP_ID stat -c %s $REC_DIR/$(newest aac)" | tr -d '\r')"
recording_now && { echo "FAIL: it started recording again by itself"; adb_ shell am force-stop "$APP_ID"; exit 1; }
rec_wipe; keep_zeros off; keep_all off
if echo "$J" | grep -q '"recovered": true' && echo "$J" | grep -q '"state": "finalized"' && [ "$AFTER" -gt 0 ] && [ -n "$MSG$NOTE" ]; then
  echo "PASS: $AFTER bytes kept after the kill, and the app said so"
else
  echo "FAIL"; exit 1
fi
