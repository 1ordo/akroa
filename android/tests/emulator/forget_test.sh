#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# "Forget last 10 minutes": the sound leaves the phone, the recording goes on in a new
# part, and the server is asked to forget when it already had a recording from that time.
#
# Start the mock server first, in another terminal:
#   ./gradlew :mock-server:run --args="8795 test-token"
# No sound is injected: the files hold the emulator's own quiet floor.
set -u
. "$(dirname "$0")/lib.sh" || exit 1
MOCK_PORT="${MOCK_PORT:-8795}"; MOCK="http://127.0.0.1:$MOCK_PORT"
state() { curl -s "$MOCK/__mock/state"; }
count() { state | "$PY" -c 'import json,sys; d=json.load(sys.stdin); print(len(d[sys.argv[1]]))' "$1"; }
local_count() { rec_ls | grep -c '\.aac$'; }
FAILS=0; fail() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }

curl -sf "$MOCK/__mock/state" | grep -q '"forgets"' || { echo "the mock server is not running at $MOCK"; exit 1; }
curl -s -X POST "$MOCK/__mock/reset" >/dev/null
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; keep_zeros on; keep_all on; adb_ logcat -c
adb_ shell "am start -n $APP_ID/app.akroa.MainActivity --es akroa_pair 'akroa://pair?url=http://10.0.2.2:$MOCK_PORT&token=test-token' --ez akroa_wifi_only false" >/dev/null
sleep 3
watch_start || exit 1

echo "1. A recording that is already on the server"
ui tap "Start recording"; sleep 8; ui tap "Stop recording"
for _ in $(seq 1 20); do [ "$(count recordings)" = 1 ] && [ "$(local_count)" = 0 ] && break; sleep 1; done
[ "$(count recordings)" = 1 ] && echo "   uploaded and confirmed" || fail "the first recording did not reach the server"

echo "2. Forget while a second one is being recorded"
ui tap "Start recording"; sleep 8
BEFORE="$(newest aac)"
ui tap "Forget last 10 minutes"; sleep 1; ui tap "Forget"; sleep 2
ui has "forgotten" && echo "   the app says so" || fail "no message after the forget"
recording_now && echo "   still recording after the forget" || fail "the recording stopped"
adb_ shell "run-as $APP_ID ls $REC_DIR" | grep -q "$BEFORE" && fail "the forgotten sound is still on the phone" || echo "   the forgotten sound is gone from the phone"
sleep 5; ui tap "Stop recording"; sleep 3
for _ in $(seq 1 20); do [ "$(count forgets)" -ge 1 ] && break; sleep 1; done
[ "$(count forgets)" -ge 1 ] && echo "   the server was asked to forget: $(state | "$PY" -c 'import json,sys; f=json.load(sys.stdin)["forgets"][0]; print(f["from"], "to", f["to"])')" || fail "the server was not asked to forget"
echo "   on the server now: $(count recordings) recording(s)"

adb_ shell am force-stop "$APP_ID"; watch_stop || FAILS=$((FAILS + 1))
rec_wipe; keep_zeros off; keep_all off
[ $FAILS = 0 ] && echo "PASS: forget works on the phone and reaches the server" || exit 1
