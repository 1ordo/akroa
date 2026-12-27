#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# A phone call that becomes active must end the recording cleanly, with a notification,
# and the recording must not start again by itself when the call is over.
#   tests/emulator/call_test.sh
# No sound is injected. The call is a simulated one from the emulator console.
set -u
. "$(dirname "$0")/lib.sh" || exit 1
NUMBER=5550100
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; keep_zeros on; keep_all on; adb_ logcat -c; launch_unpaired; sleep 2
watch_start || exit 1
ui tap "Start recording" || { watch_stop; exit 1; }
sleep 6
adb_ emu gsm call "$NUMBER" >/dev/null; sleep 3
recording_now && echo "ringing: still recording" || echo "ringing: already stopped"
adb_ emu gsm accept "$NUMBER" >/dev/null
for _ in 1 2 3 4 5 6 7 8; do recording_now || break; sleep 0.5; done
STOPPED=1; recording_now && STOPPED=0
adb_ emu gsm cancel "$NUMBER" >/dev/null
[ $STOPPED = 0 ] && adb_ shell am force-stop "$APP_ID"
watch_stop; W=$?
sleep 4
AGAIN=0; recording_now && { AGAIN=1; adb_ shell am force-stop "$APP_ID"; }
J="$(rec_cat "$(newest json)")"
echo "$J" | grep -E '"(duration_ms|ended_reason|state)"'
NOTE="$(adb_ shell dumpsys notification --noredact | grep -i -m1 "android.title=.*call")"
echo "notification: ${NOTE:-nothing}"
adb_ logcat -d -s Akroa:I | grep "ended" | tail -1
rec_wipe; keep_zeros off; keep_all off; wake
[ $W = 0 ] || exit 1
if [ $STOPPED = 1 ] && [ $AGAIN = 0 ] && echo "$J" | grep -q '"ended_reason": "call"' && [ -n "$NOTE" ]; then
  echo "PASS: the call stopped the recording, a notification says so, and it stayed stopped"
else
  echo "FAIL: stopped=$STOPPED started_again=$AGAIN"; exit 1
fi
