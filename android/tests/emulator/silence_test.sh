#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# A quiet room ends the recording, the app waits, and the next sound starts a new recording
# linked to the one before.
#   tests/emulator/silence_test.sh
#
# The app's quiet period is five minutes. This emulator's sound card stalls for good a few
# minutes into a recording and then delivers only silence, so here the debug build's period
# is cut to 20 seconds (`short_silence on`). The five minutes are covered by the unit tests.
# Needs a freshly started emulator: one injection per boot (see inject_tone.py).
set -u
. "$(dirname "$0")/lib.sh" || exit 1
OUT="$(mktemp -d)"
FAILS=0; fail() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }
cleanup() { short_silence off; keep_zeros off; keep_all off; rm -rf "$OUT"; }
trap cleanup EXIT
finished() { adb_ shell "run-as $APP_ID ls $REC_DIR" | tr -d '\r' | grep -c '\.json$'; }

wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; adb_ logcat -c
short_silence on; keep_zeros on; keep_all on
launch_unpaired; sleep 2
watch_start || exit 1
ui tap "Start recording" || { watch_stop; exit 1; }
sleep 3
sound_card_ok || { adb_ shell am force-stop "$APP_ID"; watch_stop; exit 2; }
inject "tone:8,quiet:32,tone:600" tone || { adb_ shell am force-stop "$APP_ID"; watch_stop; exit 1; }

echo "8 s of tone, 32 s of a quiet room, then tone again"
sleep 16                                   # 16 s in: quiet for 8 s
ui has "Waiting for sound" && fail "the app gave up on the room too early"
sleep 14                                   # about 34 s in: quiet for 26 s
if ui has "Waiting for sound"; then echo "after the quiet period the app waits for sound"; else fail "the app is not waiting after the quiet period"; fi
recording_now || fail "the microphone service stopped instead of waiting"
PARTS_WAITING="$(finished)"
sleep 12                                   # the tone came back at 40 s
ui has "Waiting for sound" && fail "the sound did not start a new recording"
sleep 6
ui tap "Stop recording"; sleep 2
end_inject
watch_stop || FAILS=$((FAILS + 1))
STALLED="$(adb_ logcat -d | grep -c 'late delivering frames')"
[ "$STALLED" -gt 200 ] && echo "note: the emulator's sound card ran late $STALLED times in this run"

for f in $(adb_ shell "run-as $APP_ID ls $REC_DIR" | tr -d '\r' | grep '\.json$'); do rec_cat "$f" > "$OUT/$f"; done
"$PY" - "$OUT" "$PARTS_WAITING" <<'PYEOF' || FAILS=$((FAILS + 1))
import glob, json, sys
recs = sorted((json.load(open(p)) for p in glob.glob(sys.argv[1] + "/*.json")), key=lambda r: r["started_at"])
ok = True
def check(cond, text):
    global ok
    print(("   " if cond else "FAIL: ") + text); ok = ok and cond
for r in recs:
    print(f"   {r['client_id'][:8]}  {r['track']['duration_ms'] / 1000:6.1f} s  ended {r['ended_reason']}  previous {(r.get('previous_client_id') or 'none')[:8]}")
check(len(recs) == 2, f"two recordings were saved ({len(recs)})")
check(sys.argv[2] == "1", f"while waiting there was one recording and no new one ({sys.argv[2]})")
if len(recs) == 2:
    a, b = recs
    check(a["ended_reason"] == "silence", "the first ended because of the silence")
    check(b.get("previous_client_id") == a["client_id"], "the second is linked to the first")
    check(a["track"]["duration_ms"] < 16_000, "the first does not carry the quiet period")
    check(5_000 < b["track"]["duration_ms"] < 40_000, "the second holds the new sound")
sys.exit(0 if ok else 1)
PYEOF
rec_wipe
[ $FAILS = 0 ] && echo "PASS: silence ends the recording and sound starts a linked one" || exit 1
