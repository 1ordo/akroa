#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Follows the main branch. Runs ON the machine that holds the stack, from a
# systemd timer. When main has a commit the machine does not run, it hands
# that commit to deploy/apply.sh, which builds, tries, swaps and rolls back.
#
#   auto-update.sh setup <git address>   make the read-only key and the timer
#   auto-update.sh resume | pause        turn the timer on or off
#   auto-update.sh status                what runs, what was last done
#   auto-update.sh retry                 forget which commits failed
#   auto-update.sh run                   what the timer calls
#
# It reads one branch of one repository, with a key that can only read. It
# only ever follows main. Everything it keeps is in <folder>/auto-update.
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DIR=${AKROA_DIR:-$(cd "$HERE/../.." && pwd)}
STATE=${AUTO_UPDATE_STATE:-$DIR/auto-update}
UNIT=akroa-auto-update
[ -f "$DIR/compose.yaml" ] || { echo "$DIR does not hold the stack. Set AKROA_DIR." >&2; exit 1; }

stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
say() { echo "$(stamp) $*" | tee -a "$STATE/log"; }
# The timer comes round every few minutes. The same thing is written once,
# not once a round. $1 names the kind of note, $2 what makes it the same.
say_once() {
  local slot="$STATE/note-$1" key=$2; shift 2
  [ "$(cat "$slot" 2>/dev/null || true)" = "$key" ] && return 0
  echo "$key" > "$slot"
  say "$@"
}
git_() {
  GIT_SSH_COMMAND="ssh -i $STATE/key -o IdentitiesOnly=yes -o UserKnownHostsFile=$STATE/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=20" \
    git --git-dir="$STATE/repo.git" "$@"
}

setup() {
  local repo=${1:?usage: auto-update.sh setup <git address, like git@github.com:you/repo.git>}
  [ "$(id -u)" = 0 ] || { echo "Run this as root: it installs a systemd timer." >&2; exit 1; }
  mkdir -p -m 700 "$STATE"
  chmod 700 "$STATE"
  if [ ! -f "$STATE/key" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "akroa auto-update on $(hostname)" -f "$STATE/key"
  fi
  chmod 600 "$STATE/key"
  local host
  host=$(printf '%s' "$repo" | sed -E 's#^(ssh://)?([^@/]+@)?([^:/]+).*#\3#')
  ssh-keyscan -t ed25519 "$host" 2>/dev/null > "$STATE/known_hosts.new"
  [ -s "$STATE/known_hosts.new" ] || { echo "Could not read the host key of $host." >&2; exit 1; }
  mv "$STATE/known_hosts.new" "$STATE/known_hosts"
  printf 'REPO=%q\n' "$repo" > "$STATE/config"
  [ -d "$STATE/repo.git" ] || git init -q --bare "$STATE/repo.git"
  sed "s|@DIR@|$DIR|g" "$HERE/$UNIT.service" > "/etc/systemd/system/$UNIT.service"
  cp "$HERE/$UNIT.timer" "/etc/systemd/system/$UNIT.timer"
  systemctl daemon-reload
  cat <<NOTE
Set up, and not running yet.

1. Check that this is the real $host. Its key's fingerprint, to compare with
   the one the service publishes:
     $(ssh-keygen -lf "$STATE/known_hosts" | awk '{print $2}')
2. Give the repository the public half as a deploy key, read-only:
     $STATE/key.pub
3. Then:  $0 resume
NOTE
}

status() {
  echo "Timer: $(systemctl is-enabled "$UNIT.timer" 2>/dev/null || true), $(systemctl is-active "$UNIT.timer" 2>/dev/null || true)"
  echo "Live:  $(cat "$DIR/REVISION" 2>/dev/null || echo none)"
  echo "Last look at main: $(cat "$STATE/last-check" 2>/dev/null || echo never)"
  if [ -s "$STATE/failed" ]; then echo "Commits it gave up on or is retrying:"; sed 's/^/  /' "$STATE/failed"; fi
  echo "Last lines of $STATE/log:"
  tail -n 8 "$STATE/log" 2>/dev/null | sed 's/^/  /' || true
}

run() {
  [ -f "$STATE/config" ] || { echo "Not set up. Run: $0 setup <git address>" >&2; exit 1; }
  # shellcheck disable=SC1091
  . "$STATE/config"
  exec 8> "$STATE/lock"
  flock -n 8 || exit 0

  if ! git_ fetch -q --depth 1 "$REPO" '+refs/heads/main:refs/heads/main' 2> "$STATE/fetch-error"; then
    say_once fetch down "could not read the repository: $(tail -n 1 "$STATE/fetch-error" | cut -c1-200)"
    exit 0
  fi
  local rev live
  rm -f "$STATE/note-fetch"
  rev=$(git_ rev-parse --short=7 refs/heads/main)
  live=$(cat "$DIR/REVISION" 2>/dev/null || echo none)
  echo "$(stamp) main is $rev, live is $live" > "$STATE/last-check"
  [ "$rev" = "$live" ] && exit 0

  # A commit that did not start, or went live and had to be taken back, is
  # not tried again. A build that failed may have been the network, so it
  # gets three tries, an hour apart.
  touch "$STATE/failed"
  local hard builds last
  hard=$(grep -E "^$rev (trial|swap) " "$STATE/failed" | tail -n 1 | cut -d' ' -f2 || true)
  builds=$(grep -c -E "^$rev build " "$STATE/failed" || true)
  if [ -n "$hard" ] || [ "$builds" -ge 3 ]; then
    say_once wait "gave-up $rev" "main is at $rev, which failed here before. Not trying it again. Live stays on $live. Push a fix, or run: $0 retry"
    exit 0
  fi
  if [ "$builds" -gt 0 ]; then
    last=$(grep -E "^$rev build " "$STATE/failed" | tail -n 1 | cut -d' ' -f3)
    [ $(( $(date +%s) - last )) -ge "${BUILD_RETRY_SECONDS:-3600}" ] || exit 0
  fi

  say_once start "$rev $builds" "main is at $rev, live is $live. Updating."
  mkdir -p "$DIR/incoming"
  local log="$DIR/incoming/$rev.log" code=0
  if git_ archive --format=tar.gz refs/heads/main server speech deploy docs LICENSE README.md > "$DIR/incoming/$rev.tgz" \
     && tar -xzf "$DIR/incoming/$rev.tgz" -O deploy/apply.sh > "$DIR/incoming/$rev.apply.sh"; then
    DIR="$DIR" REV="$rev" MIN_FREE_GB="${MIN_FREE_GB:-20}" FORCE='' \
      bash "$DIR/incoming/$rev.apply.sh" > "$log" 2>&1 < /dev/null || code=$?
  else
    echo "This commit has no deploy/apply.sh, or could not be packed." > "$log"; code=10
  fi
  local result
  result=$(grep '^UPDATE-RESULT' "$log" | tail -n 1 || true)
  case $code in
    0)  say "live on $rev" ;;
    75) say_once wait "postponed $rev $result" "not on $rev yet: ${result#UPDATE-RESULT postponed: }. Trying again at the next round." ;;
    11) echo "$rev trial $(date +%s)" >> "$STATE/failed"
        say "$rev did not start in its trial run. The live server was not touched and stays on $live. Not trying this commit again. Log: $log" ;;
    12) echo "$rev swap $(date +%s)" >> "$STATE/failed"
        say "$rev went live, was not healthy, and $live was put back. Not trying this commit again. Log: $log" ;;
    *)  echo "$rev build $(date +%s)" >> "$STATE/failed"
        say "$rev did not build (try $(( builds + 1 )) of 3, code $code). The live server was not touched and stays on $live. Log: $log" ;;
  esac
}

case ${1:-} in
  setup)  shift; setup "$@" ;;
  resume) systemctl enable --now "$UNIT.timer"; echo "On. It looks at main every five minutes." ;;
  pause)  systemctl disable --now "$UNIT.timer"; echo "Paused. Nothing updates until: $0 resume" ;;
  status) status ;;
  retry)  : > "$STATE/failed"; rm -f "$STATE"/note-*; echo "Forgotten. The next round tries main again." ;;
  run)    run ;;
  *) sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
