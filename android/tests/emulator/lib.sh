# SPDX-License-Identifier: LicenseRef-Akroa
# Shared by the emulator checks. Source it:  . tests/emulator/lib.sh
# Everything here talks to an emulator only. It refuses a real phone.
#
# The checks never use a real microphone. Sound comes from inject_tone.py. Because this
# emulator build opens the computer's real microphone in some situations (see the notes
# in inject_tone.py), every check that records runs between watch_start and watch_stop.
: "${ANDROID_SDK_ROOT:?set ANDROID_SDK_ROOT to your Android SDK}"
export SERIAL="${SERIAL:-emulator-5580}"
export ADB="$ANDROID_SDK_ROOT/platform-tools/adb"
export APP_ID="${APP_ID:-app.akroa.phone}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PY="${PYTHON:-python3}"

case "$SERIAL" in emulator-*) ;; *) echo "refusing to run against $SERIAL: emulators only" >&2; return 1 2>/dev/null || exit 1;; esac
EMU_PID="$(pgrep -f "qemu-system.*-port ${SERIAL#emulator-}.*-audio none" | head -1)"
if [ -z "$EMU_PID" ]; then
  echo "refusing to run: start the emulator with tests/emulator/start_emulator.sh" >&2
  return 1 2>/dev/null || exit 1
fi
# Set once this emulator process has had sound injected. From then on it may hand the real
# microphone to a recording app, so nothing records on it again until it is restarted.
USED="${TMPDIR:-/tmp}/akroa-emulator-$EMU_PID.injected"
TRIP="${TMPDIR:-/tmp}/akroa-emulator-$EMU_PID.tripped"

adb_() { "$ADB" -s "$SERIAL" "$@"; }
ui() { "$PY" "$HERE/ui.py" "$@"; }
shot() { adb_ exec-out screencap -p > "$1"; }
launch() { adb_ shell am start -n "$APP_ID/app.akroa.MainActivity" >/dev/null; }
# Opens the debug app with no server set, so recordings stay on the phone where a check can see them.
launch_unpaired() { adb_ shell am start -n "$APP_ID/app.akroa.MainActivity" --ez akroa_unpair true >/dev/null; }
wake() { adb_ shell input keyevent KEYCODE_WAKEUP; adb_ shell wm dismiss-keyguard; }
# The debug build is debuggable, so its private files can be read with run-as.
REC_DIR="/data/data/$APP_ID/no_backup/recordings"
rec_ls() { adb_ shell "run-as $APP_ID ls -la $REC_DIR" 2>/dev/null; }
rec_cat() { adb_ exec-out run-as "$APP_ID" cat "$REC_DIR/$1"; }
rec_names() { adb_ shell "run-as $APP_ID ls -t $REC_DIR" 2>/dev/null | tr -d '\r' | grep "\.$1\$"; }
newest() { rec_names "$1" | head -1; }
rec_wipe() { adb_ shell "run-as $APP_ID sh -c 'cd $REC_DIR && rm -f ./*.aac ./*.json ./*.tmp'"; adb_ shell sync; }
recording_now() { adb_ shell dumpsys activity services "$APP_ID" 2>/dev/null | grep -q "isForeground=true"; }

# This emulator's sound card drops out now and then, also with the screen on, and then gives
# pure zeros. The app stops on that, as it should. Checks that are about something else
# switch that off for the debug build with `keep_zeros on` and back with `keep_zeros off`.
keep_zeros() {
  if [ "$1" = on ]; then adb_ shell "run-as $APP_ID touch /data/data/$APP_ID/files/test_keep_zeros"
  else adb_ shell "run-as $APP_ID rm -f /data/data/$APP_ID/files/test_keep_zeros"; fi
}

# Out of the box the app removes a recording shorter than 15 seconds and keeps a Private one
# on the phone. These checks record a few seconds at a time, as Private, and look at the file
# or wait for the upload, so they switch both rules off for the debug build with `keep_all on`
# and back with `keep_all off`. The rules themselves are covered by the unit tests.
keep_all() {
  if [ "$1" = on ]; then adb_ shell "run-as $APP_ID touch /data/data/$APP_ID/files/test_keep_all"
  else adb_ shell "run-as $APP_ID rm -f /data/data/$APP_ID/files/test_keep_all"; fi
}

# The emulator cannot carry sound for five minutes (its sound card stalls), so the silence
# check shortens the quiet period to 20 seconds in the debug build.
short_silence() {
  if [ "$1" = on ]; then adb_ shell "run-as $APP_ID touch /data/data/$APP_ID/files/test_short_silence"
  else adb_ shell "run-as $APP_ID rm -f /data/data/$APP_ID/files/test_short_silence"; fi
}

# In some boots this emulator's sound card fails at the first read and then hands out
# nothing but silence. Call after a few seconds of recording, with logcat cleared before
# the start: it says so and returns 1, so a check can stop before spending its injection.
sound_card_ok() {
  local late errs
  errs="$(adb_ logcat -d | grep -c 'pcm_readi failed')"; late="$(adb_ logcat -d | grep -c 'late delivering frames')"
  if [ "$errs" -gt 0 ] || [ "$late" -gt 50 ]; then
    echo "the emulator's sound card is not delivering in this boot ($errs read errors, $late late reads). Restart the emulator and run again." >&2
    return 1
  fi
}

# Call before anything records. Refuses an emulator that has already had sound injected.
watch_start() {
  if [ -e "$USED" ]; then
    echo "refusing to record: this emulator already had sound injected. Restart it first." >&2
    return 1
  fi
  rm -f "$TRIP"
  [ "$(uname)" = Darwin ] || return 0
  local state; state="$(python3 "$HERE/host_mic_watch.py" --once)"
  case "$state" in
    emulator=1*) echo "refusing to record: the emulator already has the computer's microphone open" >&2; return 1;;
    *others=none) ;;
    *) echo "note: another program is using the microphone (${state#*others=}). Only the emulator is watched." >&2;;
  esac
  python3 "$HERE/host_mic_watch.py" "$ADB" "$SERIAL" "$APP_ID" "$TRIP" &
  WATCH=$!
}
# Call when the app has stopped recording. Fails if the real microphone was ever opened.
watch_stop() {
  [ -n "${WATCH:-}" ] && kill "$WATCH" 2>/dev/null
  if [ -e "$TRIP" ]; then echo "FAIL: $(cat "$TRIP")" >&2; return 1; fi
}

# inject PATTERN HOLD: plays generated sound into the emulator's microphone in the
# background until end_inject. The app must already be recording.
inject() {
  recording_now || { echo "refusing to inject: the app is not recording yet" >&2; return 1; }
  STOPFILE="$(mktemp -u "${TMPDIR:-/tmp}/akroa-stop.XXXXXX")"
  : > "$USED"
  "$PY" "$HERE/inject_tone.py" --pattern "$1" --hold "${2:-tone}" --until-file "$STOPFILE" &
  INJECT=$!
}
# Ends the injected sound. Refuses while the app is still recording, because that is the
# moment this emulator would switch the app over to the real microphone.
end_inject() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do recording_now || break; sleep 1; done
  if recording_now; then adb_ shell am force-stop "$APP_ID"; echo "the app was still recording, so it was force-stopped before the sound ended" >&2; fi
  : > "$STOPFILE"; wait "$INJECT" 2>/dev/null; rm -f "$STOPFILE"
}
