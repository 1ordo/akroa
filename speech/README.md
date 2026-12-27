# Speech service

A small HTTP service between the Akroa server and a transcription model.
The model returns plain text with no times and no speakers. This service adds
both, and keeps music away from the model.

1. Converts the upload to 16 kHz mono with ffmpeg.
2. Finds speech with silero VAD and splits it by speaker. Both run on the
   CPU through sherpa-onnx. There are two splitters, see "Who speaks when".
3. Finds stretches that are music without speech with an AudioSet tagger, and
   does not send them to the model. It reports how many seconds that was.
4. Joins neighbouring turns of one speaker when the gap is short, cuts long
   turns at pauses into pieces of about 30 seconds, and drops turns with no
   speech.
5. Sends each piece to the transcription server and returns each piece with
   its own start and end.

The transcription server is any server with the OpenAI-style
`/v1/audio/transcriptions` route. It is tested with Qwen3-ASR 1.7B.

## API

`POST /asr` with the multipart field `audio_file`. Options in the query string:

| Option | Meaning |
|---|---|
| `model` | One of the ids from `/v1/models`. Default: `DEFAULT_MODEL`. An unknown id is a 400. |
| `language` | Passed to the model only when set. Leave it out for mixed-language talk. |
| `languages` | The languages the talk is expected in, as codes with commas, for example `ar,en`. Forces nothing. See "Two second looks" below. |
| `diarize` | Speaker labels on or off. Default: `DEFAULT_DIARIZE`. |
| `min_speakers`, `max_speakers` | Bounds for the speaker count. Equal values fix it. |
| `initial_prompt`, `hotwords` | Joined with a newline and sent as the model's prompt. Each is cut at 1,000 characters. |

Answer:

    {"text": "...", "language": "ar",
     "segments": [{"speaker": "0", "start": 0.49, "end": 16.99, "text": "..."}],
     "model": "qwen3-asr", "audio_seconds": 17.55,
     "dropped": {"music_seconds": 28.0, "music_intervals": [[61.0, 89.0]],
                 "music_seconds_cut_from_turns": 0.0, "no_speech_seconds": 0.3,
                 "no_speech_turns": 1, "silence_trimmed_seconds": 0.36},
     "errors": [], "stats": {...}, "timing": {...}}

`GET /health` and `GET /v1/models`, which lists the configured model ids.
`/health` also says which splitter runs: `"splitter": "nemotron"` or
`"pyannote"`.

### Who speaks when

| Splitter | Speech given to the wrong speaker | Right number of people |
|---|---|---|
| NVIDIA Nemotron 3 Diarization | 0.3% | 43 of 44 talks |
| pyannote segmentation with clustering | 28.1% | 0 of 44 talks |

Measured on 44 four-minute talks built from LibriSpeech and Arabic LibriVox
recordings: two to six people, clean, echoing, through call codecs, with
overlapping talk, in English and Arabic. Read speech is easier than a real
meeting, so expect more errors than this in use. `docs/voices.md` has the
method and the rest of the numbers.

Nemotron needs a sherpa-onnx newer than the released 2.0.4. The Dockerfile
builds it from a pinned commit. Where the installed sherpa-onnx lacks it, or
its model file is missing, the service runs the older splitter and says so in
`/health`. Nemotron finds up to eight speakers on one track and ignores
`min_speakers` and `max_speakers`.

### Voice vectors

`POST /voices` with the multipart field `audio_file`, the form field
`speakers` and the query option `track` (`mic` or `app`):

    speakers = {"SPEAKER_00": [[12.4, 31.0], [40.2, 55.9]], "SPEAKER_01": [[31.5, 39.8]]}

The times are seconds in the file sent. For each speaker the service takes up
to 90 seconds of the stretches given, the longest first, and answers one voice
vector:

    {"model": "eres2net-en-1",
     "voices": {"SPEAKER_00": {"vector": [0.021, ...], "seconds": 34.3, "mean": 0.31, "std": 0.04,
                               "alike": 11.2}}}

A speaker with under 0.4 seconds of sound is left out. `mean` and `std` say
how the vector scores against a fixed set of public voices heard the same way
(`mic`: as recorded and in a room, `app`: through call codecs). They put
scores from different sound paths on one scale:

    score(a, b) = 0.5 * ((a·b - a.mean) / a.std + (a·b - b.mean) / b.std)

Vectors made under a different `model` name must not be compared.

`alike` answers "is this one voice or two?". The speaker's sound is cut into
three-second pieces, the pieces are sorted into the two groups that differ
most, and `alike` is the score between those groups. One person scores high
against themself. Two people taken for one score low: under 4.0 in 34 of 34
cases, four of them merged by the splitter itself, against 1 of 57 single
voices. It is null when either group has under 6 seconds of sound.

The service makes a vector only when this route is called, for the speakers
named, and returns it. It keeps none on disk or in memory and logs counts
only. Whether a voice may be remembered at all is the caller's rule: the
Akroa server calls this route only for a voice its owner chose to remember
and to look for.

The public voices are in `app/data/cohort-eres2net-en-1.npz`: 200 vectors,
no sound and no names, made by `scripts/build_cohort.py` from LibriSpeech
dev-clean (CC BY 4.0) and public-domain LibriVox recordings in Arabic.

### When a turn fails

A turn is tried three times. If it still fails it is never dropped quietly.

- `ON_TURN_ERROR=mark`, the default: the transcript keeps a segment at that
  time reading `[ERROR: this part could not be transcribed: ...]`, and the
  turn is listed in `errors`.
- `ON_TURN_ERROR=fail`: the whole upload fails with HTTP 502 and the list.
- If every turn fails, the upload always fails with HTTP 502.

A turn for which the model returns empty text is counted in
`stats.turns_empty` and is not an error.

### Two second looks

A speech model that is handed a short or unclear piece sometimes writes
something nobody said. Two cases are caught, and both are answered the same
way: the piece is heard once more, differently.

- **The hint words come back as speech.** With `hotwords` or
  `initial_prompt` set, a piece of noise can be answered with the hint list
  itself. An answer that holds three of the hint terms in a row, in their
  order, is heard again without hints. `stats.prompt_echoes` counts these.
  Names inside a real sentence are not affected: they do not follow each
  other in the list's order.
- **A stray language.** With no `language` set, every piece is heard in
  whatever language the model takes it for, and a short "okay" can come back
  in another script. The languages of the talk are the ones in `languages`
  plus every language that at least 5% of the heard seconds are in. A piece
  of at most 4 seconds in any other language is heard again in the main
  one. `stats.language_retries` counts the pieces rewritten that way, and
  `stats.language_dropped` the ones that then held nothing. A longer piece
  is never second-guessed: somebody may really have switched language.
  Setting `language` turns this off, as everything is heard in it anyway.

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `ASR_BACKENDS` | none | JSON: `{"id": {"url": "http://host:8080", "model": "served-name"}}` |
| `DEFAULT_MODEL` | first backend | Model used when the request names none |
| `DEFAULT_DIARIZE` | `true` | Speaker labels when the request does not say |
| `FILTER_MUSIC` | `true` | Skip music without speech |
| `MUSIC_THRESHOLD` / `MUSIC_SPEECH_THRESHOLD` | `0.5` / `0.3` | A second counts as music only when music is at least the first and speech is below the second |
| `MUSIC_MIN_SECONDS` | `2` | Shorter music-only stretches are ignored |
| `MERGE_GAP` | `1.0` | Same-speaker neighbours closer than this are joined |
| `TARGET_TURN_SECONDS` / `MAX_TURN_SECONDS` | `30` / `36` | Turns longer than the second are cut near the first |
| `VAD_THRESHOLD` | `0.5` | Speech detector sensitivity |
| `SPEAKER_SPLITTER` | `auto` | `auto` uses Nemotron when it can run, `pyannote` forces the older splitter, `nemotron` refuses to start work without it |
| `SPEAKER_CLUSTER_THRESHOLD` | `0.5` | Older splitter only. Lower finds more speakers, higher fewer |
| `ANALYSIS_THREADS` | `4` | CPU threads for the analysis models |
| `ON_TURN_ERROR` | `mark` | See above |
| `MAX_JOBS` | `1` | Uploads worked on at the same time |

## Run and test

    ./scripts/fetch_models.sh
    docker build -t speech-service .

The script downloads the five CPU models into `./models` and checks them
against `models/SHA256SUMS`. The models are not in this repository. The build
compiles sherpa-onnx from the pinned commit, which takes several minutes.
`docker build --build-arg SHERPA_ONNX_REF= -t speech-service .` skips that
and gives the older splitter.

The tests cover the joining, cutting, dropping and time rules
(`tests/test_turns.py`), the voice arithmetic (`tests/test_voiceprint.py`) and
the HTTP contract with a stand-in model (`tests/test_api.py`). They need no
models and no network:

    pip install fastapi httpx numpy pytest python-multipart
    python -m pytest -q tests

## Privacy

- Sound is held in memory and in a temporary file for one request, then
  deleted. Nothing else is written to disk.
- Speaker embeddings are used inside one request to tell voices apart. They
  are never returned, stored or logged. A speaker is a number in one file.
- The log holds counts and timings, never words or prompts. The access log is
  off, because hint words travel in the query string and may be names.

## Known limits

- Where two people talk over each other, each speaker's turn is transcribed
  from the same sound, so words can appear twice.
- A turn with no pause for 30 seconds is cut mid-speech, counted in
  `stats.hard_cuts`.
- The music filter works in one-second steps and ignores music-only stretches
  under two seconds. Singing counts as music.
- Times are the turn's times. There are no word-level times.
- The speaker model was trained mostly on English. Arabic conversations were
  measured on six readers only, see `docs/voices.md`.
- Two similar voices at one microphone are sometimes split off as one speaker:
  3 of 36 built room talks with one person near and one further away. `alike`
  in `/voices` is there to catch it.

## Licences

This service's own code is under the repository's licence, Apache 2.0 with
the Commons Clause. See [LICENSE](../LICENSE).

### Models

| Model | Used for | Licence | Source |
|---|---|---|---|
| Qwen/Qwen3-ASR-1.7B | Transcription, in a separate server | Apache-2.0 | Hugging Face, not gated |
| NVIDIA Nemotron 3 Diarization, ONNX export | Speaker turns | [OpenMDW-1.1](https://openmdw.ai/license/1-1/) according to NVIDIA's model page. No licence file comes with the download. If you pass the model files on, for example inside an image, include a copy of that agreement. | sherpa-onnx GitHub releases |
| pyannote segmentation 3.0, ONNX export | Speaker turns, where Nemotron cannot run | MIT, licence file in the archive | sherpa-onnx GitHub releases |
| 3D-Speaker ERes2Net, VoxCeleb, 16 kHz | Speaker embedding and voice vectors | Apache-2.0 according to the 3D-Speaker project. No licence file comes with the download. | sherpa-onnx GitHub releases |
| Silero VAD v5 | Speech detection | MIT according to the Silero VAD project. No licence file comes with the download. | sherpa-onnx GitHub releases |
| Zipformer small audio tagging, AudioSet | Music detection | Apache-2.0, stated in the model's README | sherpa-onnx GitHub releases |

None of these needs a login or terms accepted where it is downloaded. The
original pyannote/segmentation-3.0 repository on Hugging Face asks visitors to
accept its conditions first. The ONNX copy that sherpa-onnx redistributes under
the same MIT licence does not.

### Data

`app/data/cohort-eres2net-en-1.npz` holds voice vectors made from LibriSpeech
dev-clean (Vassil Panayotov, Guoguo Chen, Daniel Povey and Sanjeev Khudanpur,
CC BY 4.0, https://www.openslr.org/12) and from public-domain LibriVox
recordings in Arabic. It holds no sound.

### Libraries

Versions are in `requirements.lock`.

| Library | Licence |
|---|---|
| sherpa-onnx, which bundles ONNX Runtime (MIT). The container builds it from the commit pinned in the Dockerfile. Without that build it is release 2.0.4. | Apache-2.0 |
| FastAPI | MIT |
| Starlette, Uvicorn, httpx, httpcore, click, idna | BSD-3-Clause |
| pydantic, pydantic-core, anyio, h11, annotated-types, annotated-doc, typing-inspection | MIT |
| python-multipart, opentelemetry-api | Apache-2.0 |
| NumPy | BSD-3-Clause and others, see its metadata |
| certifi | MPL-2.0 |
| typing-extensions | PSF-2.0 |
| pytest, tests only | MIT |

ffmpeg is the one GPL part. The image installs Debian's build and runs it as a
separate program. No ffmpeg code is in this repository. An image you hand to
others carries GPL software, with the same duty to offer its source as any
Debian-based image.
