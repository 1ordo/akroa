#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Puts one commit live. Runs ON the machine that holds the stack.
#
#   DIR=/opt/akroa REV=abc1234 bash apply.sh        reads incoming/$REV.tgz
#
# You do not call this yourself. deploy/update.sh sends it a commit when you
# run that, and deploy/auto-update.sh does when its timer finds a new one.
#
# In this order, and it stops at the first step that fails:
#   1. Refuses when the disk is low. It never deletes anything to make room.
#   2. Builds the new images. Nothing live is touched yet.
#   3. Starts the new server on a copy of the database, with no network, and
#      loads a page from it. A commit that cannot start stops here, and the
#      live server never noticed.
#   4. Waits until no recording is being uploaded or processed.
#   5. Keeps a copy of what runs now, swaps, and waits for healthy. If it is
#      not healthy, it puts the copy back.
#
# It touches the server and speech containers of this stack and nothing else.
#
# Exit codes: 0 live. 75 postponed, nothing changed, try again later.
# 10 did not build. 11 did not start in its trial. 12 went live, was not
# healthy, and the old one is back.
set -euo pipefail
cd "$DIR"

REASON=""; MINE=""
finish() {
  code=$?
  # Only what this run made, and only once it held the lock.
  [ -n "$MINE" ] && rm -rf "incoming/$REV" "incoming/$REV.tgz" "incoming/$REV.apply.sh" "incoming/$REV.trial"
  case $code in
    0) echo "UPDATE-RESULT ok" ;;
    75) echo "UPDATE-RESULT postponed: $REASON" ;;
    *) echo "UPDATE-RESULT failed ($code)" ;;
  esac
}
trap finish EXIT
postpone() { REASON=$1; echo "== Postponed: $1"; exit 75; }

mkdir -p incoming
exec 9> incoming/.lock
flock -n 9 || postpone "another update is running"
MINE=1

OLD=$(cat REVISION 2>/dev/null || echo none)
if [ "$OLD" = "$REV" ] && [ -z "${FORCE:-}" ]; then
  echo "Already on $REV. Nothing to do."; exit 0
fi

# 1. Room.
MIN_FREE_GB=${MIN_FREE_GB:-20}
for place in "$DIR" "$(docker info -f '{{.DockerRootDir}}')"; do
  free=$(df -BG --output=avail "$place" | tail -1 | tr -dc 0-9)
  [ "$free" -ge "$MIN_FREE_GB" ] \
    || postpone "low on space, $free GB free at $place and an update wants $MIN_FREE_GB. Nothing was deleted to make room"
done

starts() {
  docker ps --format '{{.Names}}' | sort | while read -r n; do
    echo "$n $(docker inspect -f '{{.State.StartedAt}}' "$n")"
  done
}
others() { grep -v -E '^akroa-(server|speech-[0-9]+|trial-[0-9a-f]+) ' "$1" || true; }
healthy() {
  local id; id=$(docker compose ps -q "$1")
  [ -n "$id" ] && [ "$(docker inspect -f '{{.State.Health.Status}}' "$id" 2>/dev/null)" = healthy ]
}
wait_healthy() {
  for _ in $(seq 1 72); do
    healthy akroa-server && healthy speech && return 0
    # A server that keeps dying will not get better by waiting six minutes.
    [ "$(docker inspect -f '{{.RestartCount}}' akroa-server 2>/dev/null || echo 0)" -ge 3 ] && return 1
    sleep "${POLL_SECONDS:-5}"
  done
  return 1
}
image_of() {   # The image a service's live container runs, by id. $1 is the service.
  local id; id=$(docker compose ps -q "$1" | head -1)
  [ -n "$id" ] && docker inspect -f '{{.Image}}' "$id" 2>/dev/null
}
copy_db() {   # A copy of the live database, taken while it runs, to $1.
  docker exec akroa-server python -c "
import sqlite3
s = sqlite3.connect('/data/db/akroa.sqlite'); d = sqlite3.connect('/data/db/update-copy.sqlite')
s.backup(d); d.close(); s.close()"
  mv data/db/update-copy.sqlite "$1"
}

# What runs now, to go back to. The containers are asked, not the ":local"
# names: a machine that prunes unused images also strips the spare names from
# images in use and keeps one of them, any one, so ":local" can be gone while
# the container runs on.
OLD_SERVER=$(image_of akroa-server) || postpone "cannot tell which image the server runs, so there would be nothing to go back to"
OLD_SPEECH=$(image_of speech) || postpone "cannot tell which image the speech service runs, so there would be nothing to go back to"

starts > ".starts-before-$REV.txt"
NEW="incoming/$REV"
rm -rf "$NEW"; mkdir -p "$NEW"; tar -xzf "incoming/$REV.tgz" -C "$NEW"

# 2. Build.
MODELS=$(grep -E '^SPEECH_MODELS_DIR=' .env | cut -d= -f2- || true)
MODELS=${MODELS:-./speech-models}
echo "== Models in $MODELS"
mkdir -p "$MODELS"
cp "$NEW/speech/models/SHA256SUMS" "$MODELS/SHA256SUMS"
bash "$NEW/speech/scripts/fetch_models.sh" "$MODELS" >/dev/null || { echo "== The models did not arrive whole." >&2; exit 10; }

echo "== Building the images (the speech one can take several minutes)"
docker build -q -t "akroa/server:$REV" "$NEW/server" || { echo "== The server image did not build." >&2; exit 10; }
docker build -q -t "akroa/speech:$REV" "$NEW/speech" || { echo "== The speech image did not build." >&2; exit 10; }

# 3. Trial. The new server gets the live one's settings and a copy of its
# database, and no network at all: it cannot reach the speech service, the
# language model, Slack or anything else, so nothing it does leaves the box.
echo "== Trying the new server on a copy of the database, with no network"
TRIAL="incoming/$REV.trial"; TRIAL_NAME="akroa-trial-$REV"
end_trial() { docker rm -f "$TRIAL_NAME" >/dev/null 2>&1 || true; rm -rf "$TRIAL"; }
end_trial
mkdir -m 700 "$TRIAL"            # it will hold the live server's settings for a minute
mkdir -p "$TRIAL/data/db"
copy_db "$TRIAL/data/db/akroa.sqlite"
chown -R "$(stat -c %u:%g data/db)" "$TRIAL/data"
docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' akroa-server \
  | grep -v -E '^(PATH|LANG|GPG_KEY|PYTHON[A-Z_]*|PIP_[A-Z_]*)=' | grep . > "$TRIAL/env"
chmod 600 "$TRIAL/env"
docker run -d --name "$TRIAL_NAME" --network none --env-file "$TRIAL/env" -v "$PWD/$TRIAL/data:/data" \
  --read-only --tmpfs /tmp:size=64m --cap-drop ALL --security-opt no-new-privileges:true \
  --memory 1g --pids-limit 256 "akroa/server:$REV" >/dev/null
started=""
for _ in $(seq 1 45); do
  [ "$(docker inspect -f '{{.State.Running}}' "$TRIAL_NAME" 2>/dev/null)" = true ] || break
  if docker exec "$TRIAL_NAME" python -c "
import urllib.request as u
u.urlopen('http://127.0.0.1:8000/healthz', timeout=4); u.urlopen('http://127.0.0.1:8000/login', timeout=4)" >/dev/null 2>&1; then
    started=1; break
  fi
  sleep "${TRIAL_POLL_SECONDS:-2}"
done
if [ -z "$started" ]; then
  echo "== The new server did not start. The live one was not touched. Its last lines:" >&2
  docker logs --tail 40 "$TRIAL_NAME" >&2 || true
  end_trial
  exit 11
fi
end_trial

# 4. Quiet. A restart in the middle of an upload or of a transcript costs the
# owner a retry, so wait for the server to say it is idle.
if [ -z "${SWAP_WHEN_BUSY:-}" ]; then
  waited=0; limit=$(( ${IDLE_WAIT_MINUTES:-10} * 60 ))
  while :; do
    state=$(docker exec akroa-server python -m app.busy 2>/dev/null | tail -1 || true)
    case "$state" in
      idle*) break ;;
      busy*) why="a recording is being uploaded or processed (${state#busy })" ;;
      *) postpone "the running server cannot say whether it is busy" ;;
    esac
    [ "$waited" -lt "$limit" ] || postpone "$why"
    [ "$waited" -eq 0 ] && echo "== Waiting: $why"
    sleep "${IDLE_POLL_SECONDS:-15}"; waited=$(( waited + ${IDLE_POLL_SECONDS:-15} ))
  done
fi

# 5. Swap.
RB="rollback-$OLD"; [ -e "$RB" ] && RB="$RB-$(date +%H%M%S)"
echo "== Copy of what runs now, in $DIR/$RB"
mkdir -m 700 "$RB"
cp REVISION "$RB"/ 2>/dev/null || true
cp compose*.yaml "$RB"/
tar -czf "$RB/src.tgz" --exclude=./speech/models -C src .
copy_db "$RB/akroa.sqlite"
docker tag "$OLD_SERVER" "akroa/server:rollback-$OLD"
docker tag "$OLD_SPEECH" "akroa/speech:rollback-$OLD"

echo "== Swapping to $REV"
rsync -a --delete --exclude 'speech/models/' "$NEW/" src/
for f in compose*.yaml; do [ -f "src/deploy/$f" ] && cp "src/deploy/$f" "$f"; done
docker tag "akroa/server:$REV" akroa/server:local
docker tag "akroa/speech:$REV" akroa/speech:local
echo "$REV" > REVISION
docker compose up -d --no-build 2>&1 | grep -v -E 'Running|Healthy|Waiting' || true

if wait_healthy; then
  echo "== Healthy on $REV"
else
  echo "== NOT healthy. Putting $OLD back." >&2
  docker compose logs --tail 30 akroa-server speech >&2 || true
  docker compose stop akroa-server
  docker tag "akroa/server:rollback-$OLD" akroa/server:local
  docker tag "akroa/speech:rollback-$OLD" akroa/speech:local
  find src -mindepth 1 -maxdepth 1 ! -name speech -exec rm -rf {} +
  find src/speech -mindepth 1 -maxdepth 1 ! -name models -exec rm -rf {} +
  tar -xzf "$RB/src.tgz" -C src
  cp "$RB"/compose*.yaml .
  rm -f data/db/akroa.sqlite-wal data/db/akroa.sqlite-shm
  cp "$RB/akroa.sqlite" data/db/akroa.sqlite
  chown --reference=data/db data/db/akroa.sqlite; chmod 600 data/db/akroa.sqlite
  echo "$OLD" > REVISION
  docker compose up -d --no-build
  wait_healthy && echo "== Back on $OLD, healthy. Anything uploaded in the last minutes must be sent again." >&2
  exit 12
fi

starts > ".starts-after-$REV.txt"
if diff <(others ".starts-before-$REV.txt") <(others ".starts-after-$REV.txt") >/dev/null; then
  echo "== No other container on this machine was started or stopped meanwhile."
else
  echo "== Other containers changed while this ran (not by this script):"
  diff <(others ".starts-before-$REV.txt") <(others ".starts-after-$REV.txt") || true
fi
docker compose ps --format 'table {{.Name}}\t{{.Status}}'
