# Settings

Every setting is an environment variable. With Docker they live in
`deploy/.env`. Change one, then run `docker compose up -d` in that folder.

## You must set these

| Setting | What |
|---|---|
| `AKROA_APP_TOKEN` | The password for the web page and the apps. 24 characters or more |
| `AKROA_MCP_TOKEN` | A second secret, different from the first. It can only read, and only finished Work recordings |
| `POINTS_URL` | The language model's address, ending in `/v1` |
| `POINTS_MODEL` | The model's name on that server |

## The stack

| Setting | Default | What |
|---|---|---|
| `COMPOSE_FILE` | `compose.yaml` | Which files make up the stack. See [install.md](install.md) |
| `LLM_NETWORK` | none | The Docker network your language model is on. Not needed with `compose.ollama.yaml` or `compose.host-llm.yaml` |
| `POINTS_API_KEY` | empty | Sent as a Bearer key to the language model, if it wants one |
| `ASR_IMAGE` | none | The image of the transcription server, for `compose.yaml` alone |
| `ASR_MODEL` | `Systran/faster-whisper-small` | The Whisper model, with `compose.cpu.yaml` |
| `ASR_URL` | `http://host.docker.internal:8080` | Your own transcription server, with `compose.own-asr.yaml` |
| `ASR_MODEL_DIR` | `./models/qwen3-asr-1.7b` | The Qwen3-ASR files, for `compose.yaml` alone |
| `ASR_USER`, `GID_VIDEO`, `GID_RENDER` | `1000:1000`, `44`, `991` | The account and groups the AMD model server runs as |
| `ASR_MEMORY`, `LLM_MEMORY` | `6g`, `12g` | Memory limits in the add-on files |
| `SPEECH_MODELS_DIR` | `./speech-models` | Where the five small speech models are |
| `SPEECH_CPUS`, `ANALYSIS_THREADS` | `8`, `8` | How much CPU the speech service may use |
| `AKROA_PORT` | `8790` | The port on this machine. It listens on `127.0.0.1` only |
| `PUBLIC_URL` | empty | The address your devices use. It goes into the pairing code |
| `PROXY_NETWORK` | none | Your reverse proxy's Docker network, with `compose.public.yaml` |
| `SRC` | `..` | Where the repository is, seen from the settings file |

## What the server does with a recording

| Setting | Default | What |
|---|---|---|
| `PRIVATE_PROCESSING` | `off` | `off`: a Private recording is stored and not read by any model. `full`: it gets a transcript and points, for your eyes only |
| `PERSONAL_CHECK` | `on` | Before a Work recording is processed, the server hears its opening and asks the language model if it is work. Anything but a clear yes waits for you |
| `OPENING_SECONDS` | `90` | How much of the opening that check hears. 10 to 600 |
| `LANGUAGES` | empty | The languages your meetings are in, as codes with commas, like `ar,en`. A short piece heard in a language outside the list is heard again in the main one. Empty: taken from each recording |
| `MIC_SPLIT` | `auto` | `auto`: on a call the microphone is split by speaker when the newer splitter is there. `off`: the microphone is one person, you |
| `AUDIO_DAYS` | `14` | Days before the sound of a recording is removed, unless you keep it |
| `BACKUP_DAYS` | `7` | How many nightly copies of the database are kept |
| `SLACK_WEBHOOK_URL` | empty | Empty: nothing is ever posted to Slack |

## Voices

| Setting | Default | What |
|---|---|---|
| `VOICES` | `on` | `on`: a voice you chose to remember is looked for in Work recordings. `off`: no voice is measured or matched |
| `VOICE_NAME_SCORE` | `5.0` | At this score or more a speaker gets the person's name |
| `VOICE_ASK_SCORE` | `3.0` | From this score the page asks you. Below it nothing is said |
| `VOICE_LEAD` | `1.0` | How far the best match must be ahead of the next person |

The numbers come from the measurements in [voices.md](voices.md).

## The speech service

Set in `compose.yaml`, or in the environment when you run it without Docker.
The full table is in [speech/README.md](../speech/README.md).

| Setting | Default | What |
|---|---|---|
| `ASR_BACKENDS` | none | JSON: `{"id": {"url": "http://host:8080", "model": "served-name"}}` |
| `DEFAULT_MODEL` | the first id | Which id to use when the caller names none |
| `MODELS_DIR` | `/models` | Where the five small models are |
| `SPEAKER_SPLITTER` | `auto` | `auto`, `pyannote` or `nemotron` |
| `MAX_JOBS` | `1` | Uploads worked on at the same time |

## Without Docker

The server also reads `AKROA_DATA_DIR`, the folder for the database,
sound and backups, `SPEECH_URL`, the speech service's address, and
`SPEECH_MODEL`, the id to ask it for. The compose file sets all three.

## Update scripts

| Setting | Default | What |
|---|---|---|
| `MIN_FREE_GB` | `20` | The update refuses with less free disk than this |
