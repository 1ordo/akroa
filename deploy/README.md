# Run the whole stack on one machine

Three containers in one Compose project named `akroa`:

| Service | What it does | Memory limit |
|---|---|---|
| `akroa-server` | Takes recordings from the apps, keeps the database, serves the web page and the MCP | 1 GB |
| `speech` | Splits sound by speaker, skips music, calls the model one piece at a time | 6 GB |
| `asr` | Serves Qwen3-ASR 1.7B | 12 GB |

The language model that writes the points is not part of this stack. You point
the server at one you already run, and the server only calls it.

## What you need

- Docker with Compose.
- About 20 GB of free disk and 15 GB of free memory.
- The Qwen3-ASR 1.7B model files in `./models/qwen3-asr-1.7b`.
- An image that serves that model with the OpenAI-style
  `/v1/audio/transcriptions` route. The `asr` service in `compose.yaml` is
  written for [gufo](https://github.com/gufo-org/gufo) on an AMD Ryzen AI
  machine.

This page is the reference for that stack. For any other machine, with no
GPU, with an NVIDIA GPU, or with a transcription server or language model
of your own, start with [docs/install.md](../docs/install.md). It adds one
of the `compose.*.yaml` files beside this one and leaves `compose.yaml` as
it is.
- A running OpenAI-compatible language model, and the name of the Docker
  network it is on.

## Set up

Put this folder's `compose.yaml` and `.env.example` where the stack will live,
with the repository beside or below it. `SRC` in `.env` says where the
repository is.

```bash
cp .env.example .env && chmod 600 .env
```

Fill in `.env`. Make the two tokens on the machine itself, so they never pass
through a chat or a shell history on another computer:

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(32))"
```

Fetch the five small models the speech service needs. The script checks them
against the checksums in the repository:

```bash
SRC/speech/scripts/fetch_models.sh
```

Then point `SPEECH_MODELS_DIR` in `.env` at `SRC/speech/models`, or copy that
folder to `./speech-models`.

The server runs as user 10001 and keeps everything in `./data`:

```bash
mkdir -p data && sudo chown 10001:10001 data && sudo chmod 700 data
```

Start it:

```bash
docker compose up -d --build
```

## Check it

```bash
docker compose ps
```

All three should be running and healthy. The model server needs a minute or two to load. Then, with the
app token in a shell variable:

```bash
curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8790/api/v1/health
```

The answer is `{"status":"ok","api":1}`.

## If other model servers share the GPU

This part is about gufo on an AMD machine. A GPU gives out a fixed number
of work queues, and each model server process holds some while it runs. One
process too many and the GPU never drops to idle, so the other models get
slower and the machine draws more power at rest.

Read the start of the `asr` log after the first start:

```bash
docker compose logs asr | grep queue_budget
```

A line with `queue_budget_exceeded` means there is one model server too many.
Stop one you no longer need, then run `docker compose restart asr`. To park
this stack's own model server meanwhile:

```bash
docker compose stop asr
```

Recordings sent in that state are kept and wait. The server tries each one
five times, with a longer pause each time, then marks it failed. Once the
model server is back, open **Run again** on the recording's page, choose
**Transcript** and it is heard again from the start.

## Reach it from your devices

The server listens on `127.0.0.1` only. Your devices need an HTTPS address in
front of it. There are two ways, and the first is the safer one.

### A private address

A private network such as Tailscale puts HTTPS in front of the server for your
own devices and nobody else:

```bash
tailscale serve --bg --https=443 http://127.0.0.1:8790
```

### A public address

Use this if your devices must reach the server without a private network. The
server then holds up alone: strangers can reach it, and its two tokens and its
own code are what keep them out. It was built for that. Every page needs a
sign-in, every API and MCP path needs its token, wrong sign-ins are counted
per address, a request over 1 MB is refused before it is read, and searched
words never travel in an address.

Put a reverse proxy you already run in front. The proxy must:

- serve HTTPS only, with a certificate browsers trust
- add the caller's address at the end of `X-Forwarded-For`, and set
  `X-Forwarded-Proto` and `X-Forwarded-Host`
- keep headers and bodies out of its access log
- limit how fast one address may ask

`public-route.example.yml` is such a route for Traefik. To let the proxy reach
the server, set these in `.env`:

```bash
PROXY_NETWORK=<the Docker network your proxy is on>
COMPOSE_FILE=compose.yaml:compose.public.yaml
```

Do not publish port 8790 itself. Other containers on the proxy's network can
reach the server too, and they meet the same tokens.

### Then

Set `PUBLIC_URL` in `.env` to the address, then run `docker compose up -d`
again. The pairing code on the web page uses it.

## What it does on its own

- Every container comes back after a reboot or a crash.
- The server copies its database to `data/backups` each night and keeps the
  last 7 copies. `BACKUP_DAYS` changes that.
- The copies stay on this machine unless you link a bucket on the web page,
  under Connect. Then the bucket holds the same files, and what you delete
  here leaves there too. See [docs/storage.md](../docs/storage.md).
- Sound is deleted 14 days after a recording, unless you keep it.
  `AUDIO_DAYS` changes that.
- Nothing is posted to Slack while `SLACK_WEBHOOK_URL` is empty.
- A Private recording is stored and not processed. `PRIVATE_PROCESSING=full`
  brings back a transcript and points for every Private recording.
- A Work recording is checked first: the server hears its opening, 90 seconds
  unless `OPENING_SECONDS` says otherwise, and asks the language model if it
  is work. Anything but a clear yes waits for your answer on the web page or
  in the app, and nothing from the opening is kept. This costs one extra
  speech call and one extra model call per Work recording.
  `PERSONAL_CHECK=off` turns it off.
- A voice is remembered only when you name a person on a recording's page
  and choose Remember voice. From then on the server asks the speech service
  to measure the voices of each new Work recording and names the ones that
  fit. That is one extra speech call per track, and none at all while nobody
  is remembered. `VOICES=off` turns it off. `VOICE_NAME_SCORE`,
  `VOICE_ASK_SCORE` and `VOICE_LEAD` set how sure a match must be.
- On a call the microphone is split by speaker when the speech service's
  health page says `"splitter": "nemotron"`. `MIC_SPLIT=off` takes the
  microphone for one person, as before.
- On a call the far end comes out of the speakers and the microphone hears
  it again. Microphone lines that only repeat the call track are left out of
  the transcript, and the call's words are cut off the start or end of a
  line somebody in the room said. Nothing is set for this. The log says how
  many lines it was, never which.
- `LANGUAGES=ar,en` tells the speech service which languages your meetings
  are in. Every piece is still heard in its own language. A short piece
  heard in a language outside the list is heard again in the main one. Leave
  it empty and the list is taken from each recording.
- A conversation too long for one question to the points model is read in
  parts, and one more question then makes a single list from the parts'
  points. That is one extra model call for a long recording. If it fails,
  the parts' points are kept as they are.
- When you name a voice, the points and the title that still said
  "Speaker 2" say the name. No model is asked for that.
- Container logs are capped at 30 MB each. They hold counts and timings, no
  words and no tokens.

## Update

From a checkout on your own computer, after `git push`:

```bash
deploy/update.sh <ssh host> [folder on that machine]
```

It sends exactly what `origin/main` holds, so the machine never runs code the
repository does not have. The work on the machine is `deploy/apply.sh`, in
this order:

1. It refuses when less than 20 GB is free, and deletes nothing to make room.
   `MIN_FREE_GB` changes the number.
2. It fetches any model that is missing, checks every checksum, and builds
   the new images. Nothing live is touched yet.
3. It starts the new server on a copy of the database, with no network, and
   loads a page from it. A commit that cannot start stops here, and the live
   server never notices.
4. It waits, ten minutes at most, until no recording is being uploaded or
   processed. If the server stays busy it gives up for now and changes
   nothing.
5. It copies the database and the old source into `rollback-<old revision>`,
   swaps, and waits for the server and the speech service to report healthy.
   If they do not, it puts the copy back.

The transcription container is left running. The script ends by naming every
other container on the machine whose start time changed while it ran, which
should be none.

Step 5 is the only one that can interrupt the live server, and only for a
commit that passed its trial and still failed once live. The server is then
away until the old one is back: seconds when the new server keeps crashing,
up to six minutes when it starts and never reports healthy.

The first build of the speech image compiles sherpa-onnx from source and
takes several minutes. Later builds reuse it.

`deploy/tests/test_updates.sh` tests both update scripts with a pretend
Docker. Run it as root on a Linux machine.

## Update by itself

The machine can follow `main` on its own. A systemd timer looks every five
minutes. When `main` has a commit the machine does not run, it does the five
steps above. It follows `main` and no other branch, and it touches only this
stack's server and speech containers.

Whoever can push to `main` decides what runs on the machine. Keep the
repository's write access as tight as the machine's own.

### Set up

On the machine, as root, once the stack runs from a commit that has these
scripts:

```bash
/opt/akroa/src/deploy/auto-update.sh setup git@github.com:<you>/<repository>.git
```

It makes a key pair in `/opt/akroa/auto-update/`, readable by root only,
and installs `akroa-auto-update.service` and `.timer` in
`/etc/systemd/system`. It prints the fingerprint of the git host's key:
compare it with the one the host publishes. Then give the repository the
public half, `/opt/akroa/auto-update/key.pub`, as a deploy key **without**
write access. On GitHub that is Settings, Deploy keys, Add deploy key, with
"Allow write access" left off. A deploy key reads this one repository and
nothing else. Then:

```bash
/opt/akroa/src/deploy/auto-update.sh resume
```

### See the last update

```bash
/opt/akroa/src/deploy/auto-update.sh status
```

It shows whether the timer is on, which commit is live, when it last looked
at `main`, and the last lines of `/opt/akroa/auto-update/log`. The log
gets a line when something happens: an update, a reason to wait, a failure.
It gets none when `main` has not moved. The full output of one update is
`/opt/akroa/incoming/<commit>.log`.

### What it does when things go wrong

| What | Then |
|---|---|
| The new server does not start in its trial | The live server is not touched. The commit is not tried again. |
| It went live and was not healthy | The old one is put back. The commit is not tried again. |
| The images did not build | The live server is not touched. Three tries, an hour apart, since a build can fail on a bad connection. |
| A recording is being uploaded or processed | It waits, and tries again at the next round. |
| Less than 20 GB free | It skips the update and says so in the log. It deletes nothing. |
| The repository cannot be reached | It says so once and tries again at the next round. |

A commit it gave up on stays skipped until `main` moves to a newer one. To
try the same commit again:

```bash
/opt/akroa/src/deploy/auto-update.sh retry
```

Every update leaves a `rollback-<revision>` folder and the old images, tagged
`rollback-<revision>`. This stack removes neither. Remove old ones yourself
when the disk needs it.

If a cleanup tool on the machine prunes unused images, as some server
panels do each night, the old images go with it. The folder still holds the old
source and the database copy, so an old image can be built again from
`src.tgz`. Such a prune also strips the spare names from images that are in
use and keeps one of them, any one. The update does not rely on the names:
it asks the running containers which images they run.

### Pause it

```bash
/opt/akroa/src/deploy/auto-update.sh pause
```

Nothing updates until you run it again with `resume`. `deploy/update.sh`
from your own computer still works while it is paused.

### Remove the key

1. Pause it, as above.
2. Delete the deploy key at the git host. On GitHub: Settings, Deploy keys,
   Delete. Or `gh repo deploy-key list` and `gh repo deploy-key delete <id>`.
   From that moment the key on the machine opens nothing.
3. On the machine, remove the key and the timer:

```bash
rm -rf /opt/akroa/auto-update
rm /etc/systemd/system/akroa-auto-update.service /etc/systemd/system/akroa-auto-update.timer
systemctl daemon-reload
```

## Remove

```bash
docker compose down
```

That stops the three containers and leaves `./data` and the models alone.
Delete `./data` yourself if you want the recordings gone.
