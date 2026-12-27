# Install Akroa on your own machine

Akroa is four programs that talk to each other on one machine:

| Part | What it does | Where it comes from |
|---|---|---|
| Server | Takes recordings from the apps, keeps the database, serves the web page, the API and the MCP | this repository, `server/` |
| Speech service | Cuts the sound into pieces, tells speakers apart, skips music | this repository, `speech/` |
| Transcription server | Turns each piece of sound into words | one you choose, see step 3 |
| Language model | Writes the points and the memory | one you choose, see step 4 |

Nothing leaves the machine unless you point one of the last two at a service
somewhere else.

There are two ways to install. Use Docker for a machine that stays on. Use
the second way, [without Docker](#without-docker), to try it on a laptop.

## What you need

- A Linux machine, or a Mac. Windows works through WSL 2 and is not tested.
- 8 GB of free memory for the smallest setup, 16 GB to be comfortable. The
  smallest setup used 6.6 GB at its peak when this guide was tested: 3.9 GB
  for a 4 billion parameter language model, 2.1 GB for the transcription
  server, the rest for the speech service and the server.
- 8 GB of free disk without Docker. Allow 20 GB with Docker, for the images.
  The update script refuses to run with less than 20 GB free.
- Docker with Compose 2.24 or newer, for the Docker way.
- `git`, `curl` and `python3`.

A GPU is optional. Without one it works and is slower. On a laptop without
Docker, a clip of 82 seconds took 43 seconds from sending to points.

## With Docker

### 1. Get the code

```bash
git clone https://github.com/1ordo/akroa.git
```

```bash
cd akroa/deploy
```

Everything below happens in this `deploy` folder. Your settings, your data
and the models stay in it, and git ignores them.

### 2. Make the settings file

```bash
cp .env.example .env && chmod 600 .env
```

Make two secrets. Run this twice and put one result in `AKROA_APP_TOKEN`
and the other in `AKROA_MCP_TOKEN`:

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(32))"
```

The app token is your password for the web page and the apps. The MCP token
can only read.

If the machine has fewer than 8 CPU cores, say how many the speech service
may use, or Docker refuses to start it. For 4 cores:

```bash
SPEECH_CPUS=4
ANALYSIS_THREADS=4
```

### 3. Choose the transcription server

Pick the line that fits your machine and put it in `.env`. Step 4 adds one
more name to the same `COMPOSE_FILE` line.

| Your machine | In `.env` | What runs |
|---|---|---|
| No GPU | `COMPOSE_FILE=compose.yaml:compose.cpu.yaml` | [Speaches](https://github.com/speaches-ai/speaches) with a Whisper model on the CPU |
| NVIDIA GPU | `COMPOSE_FILE=compose.yaml:compose.cpu.yaml:compose.nvidia.yaml` | The same, on the GPU |
| AMD Ryzen AI | `COMPOSE_FILE=compose.yaml` | [gufo](https://github.com/gufo-org/gufo) with Qwen3-ASR 1.7B |
| You already run one | `COMPOSE_FILE=compose.yaml:compose.own-asr.yaml` | Yours |

**No GPU.** Set the model too. `small` is a fair start, `medium` hears
better and is about three times slower:

```bash
ASR_MODEL=Systran/faster-whisper-small
```

The model is downloaded the first time the stack starts. That container is
the only one in the stack that can reach the internet, and it does so for
the download alone.

**NVIDIA.** Install the
[NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
first. Then a large model is fast enough:

```bash
ASR_MODEL=Systran/faster-whisper-large-v3
```

**AMD Ryzen AI.** This is the setup Akroa was built on. Set the image,
and put the Qwen3-ASR 1.7B model files in `./models/qwen3-asr-1.7b`:

```bash
ASR_IMAGE=ghcr.io/gufo-org/toolboxes/gufo-runtime:latest
```

`GID_VIDEO` and `GID_RENDER` in `.env` must be the numbers that
`getent group video render` prints on your machine.

**You already run one.** Any server works if it has the OpenAI-style route
`POST /v1/audio/transcriptions`, accepts `response_format=verbose_json`, and
needs no key. Set its address as a container would reach it, and the model
name it answers to:

```bash
ASR_URL=http://host.docker.internal:8080
ASR_MODEL=whisper
```

On a Mac this is the fastest setup: Docker on a Mac cannot use the GPU, and
a transcription server that runs outside Docker can. See
[whisper.cpp on a Mac](#whispercpp-on-a-mac) below.

### 4. Choose the language model

Any server that speaks the OpenAI chat API works. A model of 4 billion
parameters writes usable points. A larger one writes better ones and makes
fewer mistakes about who promised what.

| You have | Add to `COMPOSE_FILE` | In `.env` |
|---|---|---|
| Nothing yet | `:compose.ollama.yaml` | `POINTS_URL=http://llm:11434/v1` |
| Ollama or LM Studio on this machine | `:compose.host-llm.yaml` | `POINTS_URL=http://host.docker.internal:11434/v1` |
| A model server in Docker | nothing | `LLM_NETWORK=<its Docker network>` and `POINTS_URL=http://<its container name>:<port>/v1` |
| A hosted API | `:compose.host-llm.yaml` | `POINTS_URL=https://<the service>/v1` and `POINTS_API_KEY` |

Set `POINTS_MODEL` to the model's name in every case, for example
`gemma3:4b`.

**Nothing yet.** The add-on file runs [Ollama](https://ollama.com) inside
the stack. After the first start, in step 7, pull the model once.

**On this machine.** LM Studio listens on port 1234, so its address is
`http://host.docker.internal:1234/v1`. On Linux a container can only reach a
server that listens on more than `127.0.0.1`. For Ollama that means starting
it with `OLLAMA_HOST=0.0.0.0`. Close that port to other machines with your
firewall.

**A hosted API.** Your transcripts then leave your machine and go to that
company. Everything else stays.

### 5. Fetch the speech models

Five small models for cutting and speaker work. The download is about
300 MB and the folder ends at about 800 MB, because the archives stay beside
what was unpacked. The script checks each against the checksums in the
repository:

```bash
../speech/scripts/fetch_models.sh
```

Then tell the stack where they are, in `.env`:

```bash
SPEECH_MODELS_DIR=../speech/models
```

### 6. Make the data folder

The server runs as user 10001 and keeps everything in `./data`. On Linux:

```bash
mkdir -p data && sudo chown 10001:10001 data && sudo chmod 700 data
```

On a Mac, `mkdir -p data` is enough.

### 7. Start it

```bash
docker compose up -d --build
```

The first build compiles a speech library from source and takes several
minutes. The first start also downloads the transcription model.

If you chose Ollama inside the stack, pull the language model now:

```bash
docker compose exec llm ollama pull gemma3:4b
```

### 8. Check it

```bash
docker compose ps
```

Every service should say `healthy` or `running`. The transcription server
needs a few minutes on its first start. Then ask the server itself:

```bash
curl -s -H "Authorization: Bearer $(grep ^AKROA_APP_TOKEN= .env | cut -d= -f2)" http://127.0.0.1:8790/api/v1/health
```

The answer is `{"status":"ok","api":1}`.

Open `http://127.0.0.1:8790` in a browser on the same machine and sign in
with the app token.

### 9. Send a first recording

Record yourself reading a paragraph, or use any clip you are allowed to
use. Convert it to what the apps send, then send it:

```bash
ffmpeg -i clip.m4a -vn -ac 1 -ar 48000 -c:a aac -b:a 64k -f adts clip.aac
```

```bash
python3 ../server/scripts/send_clip.py clip.aac --mode work --env-file .env
```

It waits and prints the result. A clip that does not sound like a work
meeting is held and asks you first, on the web page. That is the personal
check doing its job. Answer **Work** there. To switch the check off, add the
line `PERSONAL_CHECK=off` to `.env` and start the server again.

If you moved the server to another port, add
`--url http://127.0.0.1:<port>` to the command.

### 10. Reach it from your phone and laptop

The server listens on `127.0.0.1` only. Your devices need an HTTPS address
in front of it. [deploy/README.md](../deploy/README.md#reach-it-from-your-devices)
has both ways: a private network such as Tailscale, which is the safer one,
or a public address behind your own reverse proxy.

Set `PUBLIC_URL` in `.env` to that address and run `docker compose up -d`
again. Then pair the apps: [apps.md](apps.md).

## Without Docker

For trying Akroa on one computer. Four programs in four terminals. The
commands are for a Mac or Linux with `ffmpeg`, `git`, Python 3.12 or newer
and [uv](https://docs.astral.sh/uv/) installed.

Each program needs its port free: 8080, 9000, 11434 and 8790. If another
program holds one, pick another number and use it in every command that
names that port.

Start in the folder you want the code in. Every `cd` below starts from that
same folder, so open each new terminal there.

```bash
git clone https://github.com/1ordo/akroa.git
```

### Terminal 1: the transcription server

Speaches from source, beside the Akroa folder, with a small Whisper
model:

```bash
git clone https://github.com/speaches-ai/speaches.git && cd speaches
```

```bash
uv venv && uv sync
```

```bash
PRELOAD_MODELS='["Systran/faster-whisper-small"]' STT_MODEL_TTL=-1 uv run uvicorn --factory --host 127.0.0.1 --port 8080 speaches.main:create_app
```

On a Mac, whisper.cpp is faster. See [below](#whispercpp-on-a-mac).

### Terminal 2: the speech service

```bash
cd akroa/speech
```

```bash
./scripts/fetch_models.sh
```

```bash
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
```

```bash
MODELS_DIR=$PWD/models ASR_BACKENDS='{"whisper": {"url": "http://127.0.0.1:8080", "model": "Systran/faster-whisper-small"}}' .venv/bin/uvicorn app.main:app --host 127.0.0.1 --port 9000 --no-access-log
```

`curl -s http://127.0.0.1:9000/health` should answer with `"status":"ok"`.
It also says which speaker splitter is in use. The released speech library
gives the older one, `pyannote`. The Docker image builds the newer one.

### Terminal 3: the language model

With [Ollama](https://ollama.com) installed and running. On a Mac, open the
Ollama app. On Linux, run `ollama serve` in a terminal of its own. Then
fetch a model, about 3 GB:

```bash
ollama pull gemma3:4b
```

Ollama then answers on `http://127.0.0.1:11434/v1`. LM Studio and
llama.cpp work the same way on their own ports.

### Terminal 4: the server

```bash
cd akroa/server
```

```bash
cat > .env <<EOF
AKROA_APP_TOKEN=$(python3 -c "import secrets; print(secrets.token_urlsafe(32))")
AKROA_MCP_TOKEN=$(python3 -c "import secrets; print(secrets.token_urlsafe(32))")
AKROA_DATA_DIR=$PWD/data
SPEECH_URL=http://127.0.0.1:9000
SPEECH_MODEL=whisper
POINTS_URL=http://127.0.0.1:11434/v1
POINTS_MODEL=gemma3:4b
EOF
chmod 600 .env
```

```bash
set -a && . ./.env && set +a && uv run uvicorn app.main:app_from_env --factory --host 127.0.0.1 --port 8790
```

Check it from a fifth terminal, in the `server` folder:

```bash
curl -s -H "Authorization: Bearer $(grep ^AKROA_APP_TOKEN= .env | cut -d= -f2)" http://127.0.0.1:8790/api/v1/health
```

The answer is `{"status":"ok","api":1}`.

Open `http://127.0.0.1:8790` and sign in with the app token from
`server/.env`. Send a first clip as in [step 9](#9-send-a-first-recording),
with `--env-file .env` from the `server` folder:

```bash
python3 scripts/send_clip.py clip.aac --mode work --env-file .env
```

To look around without any model at all, the demo fills a throwaway server
with made-up recordings:

```bash
uv run python scripts/demo.py
```

### whisper.cpp on a Mac

whisper.cpp uses the Mac's GPU. Install it, fetch a model, and run its
server:

```bash
brew install whisper.cpp
```

```bash
curl -L -o ggml-large-v3-turbo.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin
```

```bash
whisper-server --host 127.0.0.1 --port 8080 -m ./ggml-large-v3-turbo.bin -l auto --inference-path /v1/audio/transcriptions -nlp
```

It ignores the model name, so any name works in `ASR_BACKENDS` or
`ASR_MODEL`. Leave `-l auto` in: without it every recording is taken for
English. For the Docker stack to reach it, start it with `--host 0.0.0.0`
and keep the port closed to other machines.

## Other transcription servers

What the speech service sends is a WAV file, 16 kHz mono, as `file`, with
`model`, `response_format=verbose_json`, and sometimes `prompt` and
`language`. It reads `text` and `language` from the answer. It sends no key.

| Server | Fits | Notes |
|---|---|---|
| Speaches | Yes, tested from source | Models must be installed first, `PRELOAD_MODELS` does it |
| whisper.cpp `whisper-server` | Yes, by its documentation | Start with `--inference-path /v1/audio/transcriptions -l auto` |
| gufo with Qwen3-ASR | Yes, tested | AMD Ryzen AI machines only |
| LocalAI | Yes, by its documentation | |
| vLLM with a Whisper model | Yes, by its documentation | |
| vLLM with Qwen3-ASR | No | It refused `verbose_json` for this model when this was written |

"By its documentation" means the route and fields match on paper and nobody
here has run it. If you get one working, a pull request for this table is
welcome.

## How this guide was checked

The way without Docker was followed from a clean folder on a Mac, command by
command, with a made-up conversation of two computer voices. It gave a
transcript with both speakers told apart and ten points. The Docker files
were checked with `docker compose config` in every combination this guide
names. The whole Docker stack was run on one AMD machine only. The CPU and
NVIDIA files, and whisper.cpp, have not been run end to end. If a step fails
for you, please [say so](https://github.com/1ordo/akroa/issues).

## What to do next

- [Pair the apps and the browser extension](apps.md)
- [Every setting](settings.md)
- [Back up and restore](backup.md)
- [Update](update.md)
- [When something does not work](troubleshooting.md)
- [Before you record other people](consent.md)
