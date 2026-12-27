#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# A generated tone played into the emulator's microphone must arrive in the file, also
# with the screen off.
#   tests/emulator/tone_test.sh [seconds] [hz]        SCREEN_OFF=1 turns the screen off
# Needs a freshly started emulator: one injection per boot (see inject_tone.py).
set -u
. "$(dirname "$0")/lib.sh" || exit 1
SECS="${1:-20}"; HZ="${2:-440}"
OUT="$(mktemp -d)"
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; keep_all on; adb_ logcat -c; launch_unpaired; sleep 2
watch_start || exit 1
ui tap "Start recording" || { watch_stop; exit 1; }
sleep 3
sound_card_ok || { adb_ shell am force-stop "$APP_ID"; watch_stop; exit 2; }
inject "tone:$SECS@$HZ" tone || { adb_ shell am force-stop "$APP_ID"; watch_stop; exit 1; }
if [ "${SCREEN_OFF:-0}" = 1 ]; then
  sleep 3; adb_ shell input keyevent KEYCODE_SLEEP; sleep "$((SECS - 6))"
  adb_ shell dumpsys power | grep -m1 "mWakefulness="
  wake; sleep 1
else
  sleep "$SECS"
fi
ui tap "Stop recording"; sleep 2
end_inject
watch_stop || exit 1
adb_ logcat -d -s Akroa:I | grep "ended" | tail -1
F="$(newest aac)"; [ -n "$F" ] || { echo "FAIL: no recording was saved"; exit 1; }
rec_cat "$F" > "$OUT/rec.aac"; rec_cat "${F%.aac}.json" > "$OUT/rec.json"
grep -E '"(duration_ms|ended_reason|state|mode)"' "$OUT/rec.json"
"$PY" "$HERE/analyze.py" "$OUT/rec.aac" --freq "$HZ" --min-seconds "$SECS"; RC=$?
rm -rf "$OUT"; rec_wipe; keep_all off
[ $RC = 0 ] && echo "PASS: the tone is in the file" || { echo "FAIL: the tone is not in the file, or the file is too short"; exit 1; }
