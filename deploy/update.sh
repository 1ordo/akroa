#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Put the pushed main branch on the machine that runs the stack.
#
#   deploy/update.sh <ssh host> [folder on that machine]     default /opt/akroa
#
# Run it from a checkout after `git push`. It refuses anything that is not
# exactly origin/main, so the machine only ever runs what the repository holds.
#
# The work on the machine is deploy/apply.sh from the commit being sent: it
# builds first, tries the new server on a copy of the database, waits until
# no recording is being uploaded or processed, keeps a rollback copy, swaps,
# and puts the copy back if the new one is not healthy. It touches the server
# and speech containers of this stack and nothing else, and it prints every
# other container whose start time changed while it ran.
#
#   SWAP_WHEN_BUSY=1 deploy/update.sh ...    do not wait for the server to be idle
#   FORCE=1 deploy/update.sh ...             run even if this commit is live
#
# deploy/auto-update.sh does the same from a timer on the machine itself.
set -euo pipefail

HOST=${1:?usage: deploy/update.sh <ssh host> [folder]}
DIR=${2:-/opt/akroa}

cd "$(git rev-parse --show-toplevel)"
[ -z "$(git status --porcelain)" ] || { echo "There are uncommitted changes. Commit them first." >&2; exit 1; }
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
  || { echo "This checkout is not origin/main. Push, or check out main, first." >&2; exit 1; }
REV=$(git rev-parse --short=7 HEAD)

# Over a poor connection ssh drops. So the work runs detached on the machine,
# writing a log, and this side only watches the log and reconnects.
LOG="$DIR/incoming/$REV.log"
remote() { ssh -o ConnectTimeout=20 -o ServerAliveInterval=15 "$HOST" "$@"; }

if remote "pgrep -f 'incoming/[0-9a-f]*\\.(update|apply)\\.sh' >/dev/null"; then
  echo "An update is already running on $HOST. Watching it."
  LOG=$(remote "ls -t $DIR/incoming/*.log | head -1")
else
  echo "Sending $REV to $HOST:$DIR"
  remote "mkdir -p '$DIR/incoming'"
  git archive --format=tar.gz HEAD server speech deploy docs LICENSE README.md \
    | remote "cat > '$DIR/incoming/$REV.tgz.part' && mv '$DIR/incoming/$REV.tgz.part' '$DIR/incoming/$REV.tgz'"
  # "cd; cmd &" and not "cd && cmd &": the second keeps a shell on the ssh
  # channel until the work ends, and ssh would wait for it.
  remote "cd '$DIR'; tar -xzf 'incoming/$REV.tgz' -O deploy/apply.sh > 'incoming/$REV.apply.sh'; DIR='$DIR' REV='$REV' FORCE='${FORCE:-}' SWAP_WHEN_BUSY='${SWAP_WHEN_BUSY:-}' setsid nohup bash 'incoming/$REV.apply.sh' > '$LOG' 2>&1 < /dev/null &"
fi

seen=0
while :; do
  if out=$(remote "tail -n +$((seen + 1)) '$LOG'" 2>/dev/null); then
    if [ -n "$out" ]; then
      printf '%s\n' "$out"
      seen=$((seen + $(printf '%s\n' "$out" | wc -l)))
      case "$out" in
        *"UPDATE-RESULT ok"*) exit 0 ;;
        *"UPDATE-RESULT postponed"*) exit 75 ;;
        *"UPDATE-RESULT failed"*) exit 1 ;;
      esac
    fi
  else
    echo "(connection lost, the update goes on by itself, trying again)" >&2
  fi
  sleep 10
done
