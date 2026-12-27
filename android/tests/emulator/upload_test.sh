#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# The upload queue against the mock server, from the emulator:
#   1. with Wi-Fi off a recording waits on the phone, and goes up when Wi-Fi is back
#   2. the copy on the phone is deleted only after the server confirmed it
#   3. a server that answers 503 is tried again after a wait
#   4. a server that answers 400 is not tried again, and the app says so
#
# Start the mock server first, in another terminal:
#   ./gradlew :mock-server:run --args="8795 test-token"
# No sound is injected: the files hold the emulator's own quiet floor.
set -u
. "$(dirname "$0")/lib.sh" || exit 1
MOCK_PORT="${MOCK_PORT:-8795}"
MOCK="http://127.0.0.1:$MOCK_PORT"
state() { curl -s "$MOCK/__mock/state"; }
field() { "$PY" -c 'import json,sys; d=json.load(sys.stdin); r=[x for x in d["recordings"] if x["client_id"]==sys.argv[1]]; print((r[0]["tracks"].get("mic",{}).get(sys.argv[2],"") if r else ""))' "$1" "$2"; }
local_field() { rec_cat "$1.json" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); k=sys.argv[1]; print(d["track"][k] if k in d["track"] else d.get(k))' "$2"; }
record() { ui tap "Start recording" || return 1; sleep "$1"; ui tap "Stop recording"; sleep 2; newest json | sed 's/\.json$//'; }
wait_for() { local i; for i in $(seq 1 "$1"); do eval "$2" && return 0; sleep 2; done; return 1; }
FAILS=0; fail() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }

curl -sf "$MOCK/__mock/state" | grep -q '"forgets"' || { echo "the mock server is not running at $MOCK"; exit 1; }
curl -s -X POST "$MOCK/__mock/reset" >/dev/null
wake; adb_ shell am force-stop "$APP_ID"; rec_wipe; keep_zeros on; keep_all on; adb_ logcat -c
adb_ shell "am start -n $APP_ID/app.akroa.MainActivity --es akroa_pair 'akroa://pair?url=http://10.0.2.2:$MOCK_PORT&token=test-token' --ez akroa_wifi_only true" >/dev/null
sleep 3
watch_start || exit 1

echo "1. Wi-Fi off: the recording waits"
adb_ shell svc wifi disable; sleep 4
A="$(record 8)"; echo "   recorded $A"
sleep 12
[ "$(local_field "$A" state)" = finalized ] || fail "expected the recording to wait as finalized, got $(local_field "$A" state)"
[ -z "$(state | field "$A" bytes)" ] && echo "   nothing was sent over mobile data" || fail "it was uploaded without Wi-Fi"
LOCAL_SHA="$(local_field "$A" sha256)"; LOCAL_BYTES="$(local_field "$A" bytes)"

echo "2. Wi-Fi back: it goes up, and only then the phone's copy is deleted"
adb_ shell svc wifi enable
wait_for 45 '[ "$(local_field "$A" state)" = confirmed ]' || fail "not confirmed within 90 s"
[ "$(state | field "$A" sha256)" = "$LOCAL_SHA" ] && echo "   server holds $LOCAL_BYTES bytes with the same SHA-256" || fail "the server's copy differs"
adb_ shell "run-as $APP_ID ls $REC_DIR" | grep -q "$A.aac" && fail "the phone's copy is still there after confirmation" || echo "   the phone's copy is gone, its description is kept"

echo "3. The server answers 503 twice: tried again after a wait"
curl -s -X POST "$MOCK/__mock/fail" -d '{"pattern":"^PUT ","status":503,"times":2}' >/dev/null
B="$(record 6)"; echo "   recorded $B"
sleep 6
adb_ shell "run-as $APP_ID ls $REC_DIR" | grep -q "$B.aac" && echo "   after the first refusal the phone still has its copy" || fail "the phone's copy was deleted before confirmation"
wait_for 75 '[ "$(local_field "$B" state)" = confirmed ]' && echo "   confirmed after retries" || fail "not confirmed within 150 s"

echo "4. The server answers 400: not tried again, and the app says so"
curl -s -X POST "$MOCK/__mock/fail" -d '{"pattern":"^POST /api/v1/recordings$","status":400,"times":1}' >/dev/null
C="$(record 6)"; echo "   recorded $C"
wait_for 15 '[ "$(local_field "$C" state)" = failed ]' || fail "expected failed, got $(local_field "$C" state)"
adb_ shell "run-as $APP_ID ls $REC_DIR" | grep -q "$C.aac" && echo "   the phone keeps the recording" || fail "the phone's copy is gone"
NOTE="$(adb_ shell dumpsys notification --noredact | grep -m1 "android.title=.*could not be sent")"
[ -n "$NOTE" ] && echo "   notification: $(echo "$NOTE" | sed 's/.*String (//; s/)$//')" || fail "no notification about the refused upload"
BEFORE="$(state | "$PY" -c 'import json,sys; print(json.load(sys.stdin)["requests"])')"; sleep 40
AFTER="$(state | "$PY" -c 'import json,sys; print(json.load(sys.stdin)["requests"])')"
[ "$BEFORE" = "$AFTER" ] && echo "   no further requests in 40 s" || fail "it kept trying after a 400 ($BEFORE to $AFTER requests)"

adb_ shell am force-stop "$APP_ID"; watch_stop || FAILS=$((FAILS + 1))
adb_ logcat -d -s Akroa:I | grep "sync:" | tail -6
rec_wipe; keep_zeros off; keep_all off
[ $FAILS = 0 ] && echo "PASS: the upload queue behaves" || { echo "$FAILS check(s) failed"; exit 1; }
