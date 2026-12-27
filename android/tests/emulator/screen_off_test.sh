#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# The recording must keep running, in real time, while the screen is off, and the
# notification with Stop and Forget must be on the lock screen.
#   tests/emulator/screen_off_test.sh [seconds-with-screen-off] [folder-for-screenshots]
#
# This emulator's sound card stops delivering when its screen turns off, so the sound in
# this check is nothing but zeros. It shows that the service, its wake lock and the file
# writer survive a dark screen. Real sound with the screen off is a check for a real phone.
# No sound is injected, so it can run before tone_test.sh on the same boot.
set -u
. "$(dirname "$0")/lib.sh" || exit 1
SECS="${1:-90}"; SHOTS="${2:-}"
# A swipe lock screen, so that there is a lock screen to look at.
adb_ shell locksettings set-disabled false >/dev/null 2>&1
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe
keep_zeros on; keep_all on
adb_ logcat -c; launch_unpaired; sleep 2
watch_start || exit 1
ui tap "Start recording" || { watch_stop; exit 1; }
sleep 3
adb_ shell input keyevent KEYCODE_SLEEP; sleep 2
adb_ shell dumpsys power | grep -m1 "mWakefulness="
adb_ shell dumpsys power | grep -q "akroa:recording" && echo "wake lock held" || echo "WARNING: wake lock not held"
A="$(adb_ shell "run-as $APP_ID stat -c %s $REC_DIR/$(newest aac)" | tr -d '\r')"
sleep "$SECS"
B="$(adb_ shell "run-as $APP_ID stat -c %s $REC_DIR/$(newest aac)" | tr -d '\r')"
echo "file grew from $A to $B bytes with the screen off"
recording_now && echo "still recording after $SECS s with the screen off" || echo "FAIL: not recording any more"
# Light the screen without unlocking: this is the lock screen. The screen reader used by
# these scripts cannot read a lock screen, so a picture is saved for a person to look at.
adb_ shell input keyevent KEYCODE_WAKEUP; sleep 2
adb_ shell dumpsys window | grep -m1 -o "isKeyguardShowing=[a-z]*"
[ -n "$SHOTS" ] && shot "$SHOTS/lock_screen.png"
wake; sleep 1
ui tap "Stop recording"; sleep 2
recording_now && { echo "FAIL: Stop did not stop it"; adb_ shell am force-stop "$APP_ID"; }
watch_stop; W=$?
keep_zeros off; keep_all off
LINE="$(adb_ logcat -d -s Akroa:I | grep "ended" | tail -1)"; echo "$LINE"
rec_wipe; wake
[ $W = 0 ] || exit 1
SOUND="$(echo "$LINE" | sed -n 's/.*sound \([0-9]*\) ms.*/\1/p')"; WALL="$(echo "$LINE" | sed -n 's/.*wall \([0-9]*\) ms.*/\1/p')"
if [ -n "$SOUND" ] && [ "$SOUND" -ge "$((SECS * 1000))" ] && [ "$((WALL - SOUND))" -lt "$((WALL / 50 + 500))" ] && echo "$LINE" | grep -q "ended USER"; then
  echo "PASS: recorded $SOUND ms of $WALL ms across $SECS s with the screen off"
else
  echo "FAIL: see the line above"; exit 1
fi
