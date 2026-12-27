#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Tests deploy/apply.sh and deploy/auto-update.sh without Docker and without
# a stack: a pretend `docker` on the PATH plays the containers, and a git
# repository in a temporary folder plays the remote. Linux only (it uses
# flock, GNU df and GNU stat, like the scripts). Run it as root, since the
# scripts hand files to the data folder's owner:
#
#   sudo bash deploy/tests/test_updates.sh
#
# What a commit does is decided by files in its server/ folder:
#   server/NO_BUILD   the image does not build
#   server/STARTS     the server starts in its trial
#   server/HEALTHY    the server is healthy once live
set -euo pipefail

DEPLOY=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export FAKE="$T/fake"; mkdir -p "$FAKE/images" "$T/bin" "$T/dockerroot"
export POLL_SECONDS=0 TRIAL_POLL_SECONDS=0 IDLE_POLL_SECONDS=0 IDLE_WAIT_MINUTES=0 BUILD_RETRY_SECONDS=3600
# The scripts want 20 GB free before an update. This machine's disk is not
# what is tested here, so ask for none. The low disk cases set their own.
export MIN_FREE_GB=0

cat > "$T/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
# Plays Docker. $FAKE holds what it remembers, $FAKE/calls what it was asked.
echo "$*" >> "$FAKE/calls"
img() { echo "$FAKE/images/$(echo "$1" | tr '/:' '__')"; }
case "$1" in
  info) echo "${FAKE%/fake}/dockerroot" ;;
  ps) printf 'akroa-server\nakroa-speech-1\nsomebody-elses\n' ;;
  build)
    [ -e "$5/NO_BUILD" ] && exit 1
    mkdir -p "$(img "$4")"; for f in STARTS HEALTHY; do [ -e "$5/$f" ] && touch "$(img "$4")/$f"; done; echo sha256:fake ;;
  tag) rm -rf "$(img "$3")"; cp -r "$(img "$2")" "$(img "$3")" ;;
  run) image="${*: -1}"; echo "$image" > "$FAKE/trial-image"; echo trial-id ;;
  rm|logs) : ;;
  exec)
    case "$2" in
      akroa-trial-*) [ -e "$(img "$(cat "$FAKE/trial-image")")/STARTS" ] ;;
      akroa-server)
        if [ "$4" = "-m" ]; then cat "$FAKE/busy"; grep -q '^idle' "$FAKE/busy"
        else cp data/db/akroa.sqlite data/db/update-copy.sqlite; fi ;;
    esac ;;
  inspect)
    case "$3" in
      '{{.Image}}') echo "sha256:$4" ;;
      '{{.State.StartedAt}}') echo "2026-01-01T00:00:00Z" ;;
      '{{range .Config.Env}}{{println .}}{{end}}') printf 'AKROA_APP_TOKEN=a-secret\nPATH=/bin\n' ;;
      '{{.State.Running}}') [ -e "$(img "$(cat "$FAKE/trial-image")")/STARTS" ] && echo true || echo false ;;
      '{{.State.Health.Status}}')
        if [ "$4" = id-speech ] || [ -e "$(img akroa/server:local)/HEALTHY" ]; then echo healthy; else echo starting; fi ;;
      '{{.RestartCount}}') [ -e "$(img akroa/server:local)/HEALTHY" ] && echo 0 || echo 5 ;;
    esac ;;
  compose)
    case "$2" in
      ps) if [ "$3" = -q ]; then echo "id-$4"; else echo "NAME STATUS"; fi ;;
      up) # A new server that is not healthy still got to write to the database first.
          [ -e "$(img akroa/server:local)/HEALTHY" ] || echo "changed by the new server" >> data/db/akroa.sqlite
          for c in akroa-server speech; do
            rm -rf "$(img "sha256:id-$c")"; cp -r "$(img "akroa/${c#akroa-}:local")" "$(img "sha256:id-$c")"
          done ;;
    esac ;;
esac
DOCKER
chmod +x "$T/bin/docker"
export PATH="$T/bin:$PATH"

fails=0
check() {
  if eval "$2"; then echo "  ok   $1"; return; fi
  echo "  FAIL $1   [$2]"; fails=$((fails + 1))
  [ -f "$T/out" ] && tail -n 6 "$T/out" | sed 's/^/       | /'
}

# A folder like the one on the machine, running commit "old".
install_dir() {
  D="$T/stack-$1"; rm -rf "$D"; mkdir -p "$D/data/db" "$D/src/server" "$D/src/speech/models" "$D/incoming"
  echo old > "$D/REVISION"; echo "name: akroa" > "$D/compose.yaml"; echo "SPEECH_MODELS_DIR=./src/speech/models" > "$D/.env"
  echo "the old code" > "$D/src/server/code"; echo "a model" > "$D/src/speech/models/model.bin"
  echo "the owner's data" > "$D/data/db/akroa.sqlite"
  rm -rf "$FAKE/images"; mkdir -p "$(dirname "$FAKE/images/x")" "$FAKE/images/akroa_server_local" "$FAKE/images/akroa_speech_local"
  touch "$FAKE/images/akroa_server_local/STARTS" "$FAKE/images/akroa_server_local/HEALTHY"
  echo "the old speech" > "$FAKE/images/akroa_speech_local/code"
  # The live containers run those two images, held by id whatever they are called.
  cp -r "$FAKE/images/akroa_server_local" "$FAKE/images/sha256_id-akroa-server"
  cp -r "$FAKE/images/akroa_speech_local" "$FAKE/images/sha256_id-speech"
  echo idle > "$FAKE/busy"; : > "$FAKE/calls"
}
# The files of a commit. $1 is the folder, the rest the marker files in server/.
commit_files() {
  local d=$1; shift
  mkdir -p "$d/server" "$d/speech/models" "$d/speech/scripts" "$d/deploy" "$d/docs"
  rm -f "$d/server/NO_BUILD" "$d/server/STARTS" "$d/server/HEALTHY"
  for f in "$@"; do touch "$d/server/$f"; done
  echo "the new code $*" > "$d/server/code"
  : > "$d/speech/models/SHA256SUMS"; printf '#!/bin/sh\nexit 0\n' > "$d/speech/scripts/fetch_models.sh"
  cp "$DEPLOY/apply.sh" "$DEPLOY/auto-update.sh" "$d/deploy/"; echo "name: akroa" > "$d/deploy/compose.yaml"
  echo docs > "$d/docs/x"; echo l > "$d/LICENSE"; echo r > "$d/README.md"
}
# Hands commit $2 (marker files after it) to apply.sh in a fresh folder $1.
apply() {
  local name=$1 rev=$2; shift 2
  install_dir "$name"
  [ -z "${MEANWHILE:-}" ] || eval "$MEANWHILE"
  commit_files "$T/commit" "$@"
  tar -czf "$D/incoming/$rev.tgz" -C "$T/commit" .
  code=0; DIR="$D" REV="$rev" bash "$DEPLOY/apply.sh" > "$T/out" 2>&1 || code=$?
}

echo "apply.sh"
apply good abc1111 STARTS HEALTHY
check "a good commit goes live" '[ $code = 0 ] && [ "$(cat "$D/REVISION")" = abc1111 ] && grep -q "the new code" "$D/src/server/code"'
check "it kept a copy of the old source and the database" '[ "$(cat "$D/rollback-old/akroa.sqlite")" = "the owner'"'"'s data" ] && [ "$(cat "$D/rollback-old/REVISION")" = old ] && tar -tzf "$D/rollback-old/src.tgz" | grep -q server/code'
check "the models were left where they are" '[ -f "$D/src/speech/models/model.bin" ]'
check "the trial ran with no network and was taken away" 'grep -q "^run -d --name akroa-trial-abc1111 --network none " "$FAKE/calls" && grep -q "^rm -f akroa-trial-abc1111" "$FAKE/calls" && [ ! -e "$D/incoming/abc1111.trial" ]'
check "it says ok and leaves nothing in incoming" 'grep -q "^UPDATE-RESULT ok" "$T/out" && [ -z "$(ls "$D/incoming")" ]'

apply nostart abc2222
check "a commit that does not start stops at the trial" '[ $code = 11 ] && grep -q "^UPDATE-RESULT failed (11)" "$T/out"'
check "the live server was never touched" '[ "$(cat "$D/REVISION")" = old ] && grep -q "the old code" "$D/src/server/code" && ! grep -q "^compose up" "$FAKE/calls" && ! grep -q "^tag " "$FAKE/calls" && [ ! -e "$D/rollback-old" ]'
check "the copy of the settings it tried with is gone" '[ ! -e "$D/incoming/abc2222.trial" ]'

apply unhealthy abc3333 STARTS
check "a commit that is not healthy once live is taken back" '[ $code = 12 ] && [ "$(cat "$D/REVISION")" = old ] && grep -q "the old code" "$D/src/server/code"'
check "the database is the copy from before the swap" '[ "$(cat "$D/data/db/akroa.sqlite")" = "the owner'"'"'s data" ]'
check "the old image runs again and the models are still there" '[ -e "$FAKE/images/akroa_server_local/HEALTHY" ] && [ -f "$D/src/speech/models/model.bin" ] && grep -q "Back on old, healthy" "$T/out"'

install_dir busy; commit_files "$T/commit" STARTS HEALTHY; tar -czf "$D/incoming/abc4444.tgz" -C "$T/commit" .
echo "busy uploading=1 processing=0 queued=0" > "$FAKE/busy"
code=0; DIR="$D" REV=abc4444 bash "$DEPLOY/apply.sh" > "$T/out" 2>&1 || code=$?
check "it does not swap while a recording is being uploaded" '[ $code = 75 ] && grep -q "^UPDATE-RESULT postponed: a recording is being uploaded or processed (uploading=1" "$T/out" && [ "$(cat "$D/REVISION")" = old ] && ! grep -q "^compose up" "$FAKE/calls"'
tar -czf "$D/incoming/abc4444.tgz" -C "$T/commit" .; : > "$FAKE/busy"
code=0; DIR="$D" REV=abc4444 bash "$DEPLOY/apply.sh" > "$T/out" 2>&1 || code=$?
check "nor when the server cannot say whether it is busy" '[ $code = 75 ] && grep -q "cannot say whether it is busy" "$T/out" && [ "$(cat "$D/REVISION")" = old ]'
tar -czf "$D/incoming/abc4444.tgz" -C "$T/commit" .
code=0; DIR="$D" REV=abc4444 SWAP_WHEN_BUSY=1 bash "$DEPLOY/apply.sh" > "$T/out" 2>&1 || code=$?
check "unless told to" '[ $code = 0 ] && [ "$(cat "$D/REVISION")" = abc4444 ]'

install_dir disk; commit_files "$T/commit" STARTS HEALTHY; tar -czf "$D/incoming/abc5555.tgz" -C "$T/commit" .
code=0; DIR="$D" REV=abc5555 MIN_FREE_GB=99999999 bash "$DEPLOY/apply.sh" > "$T/out" 2>&1 || code=$?
check "low disk postpones before anything is built, and deletes nothing" '[ $code = 75 ] && grep -q "postponed: low on space" "$T/out" && ! grep -q "^build" "$FAKE/calls" && [ -d "$D/src" ] && [ -f "$D/data/db/akroa.sqlite" ]'

apply nobuild abc6666 NO_BUILD
check "a commit that does not build stops there" '[ $code = 10 ] && [ "$(cat "$D/REVISION")" = old ] && ! grep -q "^run " "$FAKE/calls"'

install_dir locked; commit_files "$T/commit" STARTS HEALTHY; tar -czf "$D/incoming/abc7777.tgz" -C "$T/commit" .
( exec 9> "$D/incoming/.lock"; flock 9; sleep 3 ) & sleep 0.5
code=0; DIR="$D" REV=abc7777 bash "$DEPLOY/apply.sh" > "$T/out" 2>&1 || code=$?
check "two updates never run at once, and the second leaves the first one's files alone" '[ $code = 75 ] && grep -q "another update is running" "$T/out" && [ -f "$D/incoming/abc7777.tgz" ]'
wait

# A cleanup tool on the machine pruned unused images overnight. That also
# strips the spare names from images in use: here ":local" is gone from the
# speech image, and its container runs on.
MEANWHILE='rm -rf "$FAKE/images/akroa_speech_local"' apply pruned abc6666 STARTS HEALTHY
check "it goes live after the machine pruned the image names" '[ $code = 0 ] && [ "$(cat "$D/REVISION")" = abc6666 ]'
check "and the copy to go back to is the image the container ran" '[ "$(cat "$FAKE/images/akroa_speech_rollback-old/code")" = "the old speech" ] && [ -e "$FAKE/images/akroa_server_rollback-old/HEALTHY" ]'


echo "auto-update.sh"
install_dir auto
ORIGIN="$T/origin"; rm -rf "$ORIGIN" "$T/work"; git init -q --bare -b main "$ORIGIN"; git init -q -b main "$T/work"
push() {   # a new commit on main with these marker files; prints its short id
  commit_files "$T/work" "$@"; echo "$RANDOM$RANDOM" > "$T/work/docs/x"
  git -C "$T/work" add -A; git -C "$T/work" -c user.name=t -c user.email=t@t commit -q -m "commit $*"
  git -C "$T/work" push -q "$ORIGIN" main; git -C "$T/work" rev-parse --short=7 HEAD
}
export AKROA_DIR="$D" AUTO_UPDATE_STATE="$D/auto-update"
mkdir -p "$AUTO_UPDATE_STATE"; echo "REPO=file://$ORIGIN" > "$AUTO_UPDATE_STATE/config"; git init -q --bare "$AUTO_UPDATE_STATE/repo.git"
LOG="$AUTO_UPDATE_STATE/log"
round() { bash "$DEPLOY/auto-update.sh" run > "$T/out" 2>&1 || echo "  FAIL the round itself ended with $?"; }
lines() { grep -c "$1" "$LOG" 2>/dev/null || true; }

a=$(push STARTS HEALTHY); round
check "a new commit on main goes live by itself" '[ "$(cat "$D/REVISION")" = "$a" ] && [ "$(lines "live on $a")" = 1 ]'
before=$(wc -l < "$LOG"); round; round
check "with nothing new it does nothing and writes nothing" '[ "$(wc -l < "$LOG")" = "$before" ] && grep -q "main is $a, live is $a" "$AUTO_UPDATE_STATE/last-check"'

b=$(push); round
check "a commit that does not start is not put live" '[ "$(cat "$D/REVISION")" = "$a" ] && [ "$(lines "$b did not start in its trial run")" = 1 ] && grep -q "^$b trial " "$AUTO_UPDATE_STATE/failed"'
: > "$FAKE/calls"; round; round; round
check "and it is not tried again, said once" '[ "$(lines "which failed here before")" = 1 ] && ! grep -q "^build" "$FAKE/calls"'

c=$(push STARTS); round; round
check "a commit that had to be taken back is not tried again either" '[ "$(cat "$D/REVISION")" = "$a" ] && [ "$(lines "$c went live, was not healthy, and $a was put back")" = 1 ] && [ "$(grep -c "^compose up" "$FAKE/calls")" = 2 ]'

d=$(push STARTS HEALTHY); round
check "the fix that follows goes live" '[ "$(cat "$D/REVISION")" = "$d" ] && [ "$(lines "live on $d")" = 1 ]'

e=$(push NO_BUILD); round; round
check "a failed build waits an hour before its next try" '[ "$(lines "$e did not build (try 1 of 3")" = 1 ] && [ "$(lines "$e did not build")" = 1 ] && [ "$(cat "$D/REVISION")" = "$d" ]'
BUILD_RETRY_SECONDS=0 round; BUILD_RETRY_SECONDS=0 round; BUILD_RETRY_SECONDS=0 round; BUILD_RETRY_SECONDS=0 round
check "and gets three tries in all" '[ "$(lines "$e did not build")" = 3 ] && [ "$(lines "$e, which failed here before")" = 1 ]'

f=$(push STARTS HEALTHY); echo "busy uploading=0 processing=1 queued=0" > "$FAKE/busy"; round; round; round
check "while a recording is processed it waits, says so once, and does not count it as a failure" '[ "$(cat "$D/REVISION")" = "$d" ] && [ "$(lines "not on $f yet: a recording is being uploaded or processed")" = 1 ] && ! grep -q "^$f " "$AUTO_UPDATE_STATE/failed"'
echo idle > "$FAKE/busy"; round
check "and goes live once the server is idle" '[ "$(cat "$D/REVISION")" = "$f" ]'

g=$(push STARTS HEALTHY); echo "MIN_FREE_GB=99999999" >> "$AUTO_UPDATE_STATE/config"; : > "$FAKE/calls"; round; round
check "low disk: it skips the update and says so in its log, once" '[ "$(cat "$D/REVISION")" = "$f" ] && [ "$(lines "not on $g yet: low on space")" = 1 ] && ! grep -q "^build" "$FAKE/calls" && ! grep -q "^$g " "$AUTO_UPDATE_STATE/failed"'
sed -i '/MIN_FREE_GB/d' "$AUTO_UPDATE_STATE/config"; round
check "and updates when there is room again" '[ "$(cat "$D/REVISION")" = "$g" ]'

git -C "$T/work" checkout -q -b other; h=$(commit_files "$T/work" STARTS HEALTHY; echo z > "$T/work/docs/x"; git -C "$T/work" add -A; git -C "$T/work" -c user.name=t -c user.email=t@t commit -q -m other; git -C "$T/work" push -q "$ORIGIN" other; git -C "$T/work" rev-parse --short=7 HEAD); round
check "it follows main and no other branch" '[ "$(cat "$D/REVISION")" = "$g" ] && [ "$h" != "$g" ]'

mv "$ORIGIN" "$ORIGIN.gone"; before=$(wc -l < "$LOG"); round; round
check "a repository it cannot reach is said once and changes nothing" '[ "$(lines "could not read the repository")" = 1 ] && [ "$(( $(wc -l < "$LOG") - before ))" = 1 ] && [ "$(cat "$D/REVISION")" = "$g" ]'

echo
[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
