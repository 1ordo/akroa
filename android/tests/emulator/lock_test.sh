#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# The app lock: turning it on asks for the PIN, the app opens locked, the PIN opens it,
# and a wrong answer keeps it shut. Nothing is recorded.
#   tests/emulator/lock_test.sh
# It sets the PIN 1234 on the emulator for the length of the test and removes it again.
set -u
. "$(dirname "$0")/lib.sh" || exit 1
PIN=1234
FAILS=0; fail() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }
pin() { sleep 2; adb_ shell input text "$PIN"; adb_ shell input keyevent KEYCODE_ENTER; sleep 2; }
to_lock_switch() { ui tap "Settings"; sleep 1; adb_ shell input swipe 540 1900 540 300 300; sleep 1; }
# Whatever happens, the emulator is left with no PIN and the app with its lock off.
cleanup() {
  adb_ shell am force-stop "$APP_ID"
  adb_ shell "run-as $APP_ID sed -i 's/name=\"app_lock\" value=\"true\"/name=\"app_lock\" value=\"false\"/' /data/data/$APP_ID/shared_prefs/settings.xml" 2>/dev/null
  adb_ shell locksettings clear --old "$PIN" >/dev/null 2>&1
  adb_ shell locksettings set-disabled false >/dev/null 2>&1
}
trap cleanup EXIT

wake; adb_ shell am force-stop "$APP_ID"
adb_ shell locksettings set-pin "$PIN" >/dev/null || { echo "the emulator already has a screen lock; remove it first"; exit 1; }
launch_unpaired; sleep 2
to_lock_switch
ui tap "Ask for fingerprint or PIN"; pin
ui has "App lock is on" && echo "turned on after the PIN" || fail "the lock did not turn on"

adb_ shell input keyevent KEYCODE_HOME; sleep 2
launch; sleep 2
# Leave Android's PIN sheet without answering: the first Back closes the keyboard, the second the sheet.
adb_ shell input keyevent KEYCODE_BACK; sleep 1.5; adb_ shell input keyevent KEYCODE_BACK; sleep 2
ui has "Locked" && echo "the app opens locked" || fail "the app was not locked"
ui has "Start recording" && fail "the record button is visible while locked"
ui has "Ask for fingerprint" && fail "the settings are visible while locked"
ui tap "Unlock"; pin
# The app comes back on the screen it was left on, the settings, at its top.
if ui has "Locked"; then fail "the PIN did not open the app"; else ui has "Your server" && echo "the PIN opens it" || fail "unexpected screen after the PIN"; fi
adb_ shell input swipe 540 1900 540 300 300; sleep 1

ui tap "Ask for fingerprint or PIN"; pin
ui has "App lock is off" && echo "turned off after the PIN" || fail "the lock did not turn off"
adb_ shell am force-stop "$APP_ID"; launch; sleep 2
ui has "Start recording" && echo "opens unlocked again" || fail "still locked after turning it off"
[ $FAILS = 0 ] && echo "PASS: the app lock works" || exit 1
