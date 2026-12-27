# What Akroa is built from

Every library, model, icon and data set that this repository ships or
downloads, with its licence. Checked on 25 December 2026 against the
projects' own pages. Versions are in the lock files named in each part.

Akroa's own code is under Apache 2.0 with the Commons Clause, in
[LICENSE](LICENSE). This page is about everything else.

Short answer: nothing here forbids commercial use or use in any country.
There is no non-commercial licence, no gated download and no bundled font or
sound. Three things come with duties, listed at the end.

## Code from other projects

The code is written for this project, with one exception. Five files of the
Mac app adapt small parts of two MIT projects, humla and Recap. Their notices
are in [mac/THIRD_PARTY_NOTICES.md](mac/THIRD_PARTY_NOTICES.md), and the
build puts that file inside the app.

No file is vendored: there is no copied library, no minified script and no
CDN link anywhere in the tree.

## Server (`server/`)

Versions in `server/requirements.txt` and `server/uv.lock`.

| Library | Licence |
|---|---|
| FastAPI, pydantic, pydantic-core, anyio, h11, annotated-types, annotated-doc, typing-inspection | MIT |
| Starlette, Uvicorn, httpx, httpcore, click, idna, MarkupSafe, Jinja2, segno | BSD |
| python-multipart, opentelemetry-api | Apache-2.0 |
| typing-extensions | PSF-2.0 |
| certifi | MPL-2.0 |
| pytest, mcp and what they bring in, for tests only | MIT, BSD, Apache-2.0 |

The image is built on `python:3.13-slim`, which is Debian.

## Speech service (`speech/`)

Versions in `speech/requirements.lock`. The full table with sources is in
[speech/README.md](speech/README.md#licences).

| Part | Licence | How it gets here |
|---|---|---|
| sherpa-onnx, with ONNX Runtime inside | Apache-2.0, MIT | compiled when the image is built |
| FastAPI, Starlette, Uvicorn, httpx, NumPy and friends | MIT, BSD, Apache-2.0, MPL-2.0 | installed when the image is built |
| ffmpeg | GPL, Debian's build | installed in the image, run as a separate program |
| Silero VAD v5 | MIT | downloaded by `fetch_models.sh` |
| 3D-Speaker ERes2Net, VoxCeleb, 16 kHz | Apache-2.0 | downloaded by `fetch_models.sh` |
| pyannote segmentation 3.0, ONNX export | MIT | downloaded by `fetch_models.sh` |
| Zipformer small audio tagging, AudioSet | Apache-2.0 | downloaded by `fetch_models.sh` |
| NVIDIA Nemotron 3 Diarization, ONNX export | [OpenMDW-1.1](https://openmdw.ai/license/1-1/) | downloaded by `fetch_models.sh` |
| `app/data/cohort-eres2net-en-1.npz`, voice vectors with no sound | made from LibriSpeech dev-clean, CC BY 4.0, and public-domain LibriVox | in the repository |

## Models you bring

The repository ships no transcription model and no language model. You
choose them. The install guide names these, and their licences are yours to
check when you pick one.

| Model | Licence |
|---|---|
| Qwen3-ASR 1.7B, the one this was tested with | Apache-2.0 |
| Whisper models, in the CPU and NVIDIA examples | MIT |
| The language model for the points | whatever you run |

## Mac and iPhone apps (`mac/`, `ios/`)

No outside library. `mac/Package.swift` has no dependencies and the iPhone
app uses the Mac app's `AppCore` and Apple's own frameworks. The symbols on
buttons are SF Symbols, drawn by the system. XcodeGen (MIT) makes the Xcode
project and is not shipped.

## Android app (`android/`)

Versions in `android/gradle/libs.versions.toml`. The list that ships with
the app is [android/NOTICE](android/NOTICE).

| Library | Licence |
|---|---|
| AndroidX: Core, Activity, Fragment, Lifecycle, Compose, Material 3, WorkManager, Biometric, CameraX | Apache-2.0. CameraX camera-core also declares BSD-3-Clause |
| Kotlin standard library, kotlinx.coroutines, kotlinx.serialization | Apache-2.0 |
| OkHttp, Okio | Apache-2.0 |
| ZXing core, Guava | Apache-2.0 |
| Checker Framework qualifiers | MIT |
| TestNG, for tests | Apache-2.0 |
| Icon shapes after Google's Material Icons | Apache-2.0 |
| Gradle wrapper | Apache-2.0 |

No Google Play services.

## Browser extension and web page

No library at all. System fonts, the project's own icons and its own mark.

## The three duties

1. **Keep the notices with the Mac and iPhone apps.** MIT asks that the
   copyright and permission notice go with every copy. The Mac build copies
   them into the app. A build you hand to others must keep them.
2. **Nemotron's agreement goes with the model.** If you pass the Nemotron
   model files on, for example inside a container image, include a copy of
   the OpenMDW-1.1 agreement and its notices. The rights under it end for
   anyone who sues claiming the model infringes.
3. **An image carries GPL software.** ffmpeg and parts of Debian are GPL.
   The source repository holds none of it. If you publish a built image, you
   owe the same offer of source as for any Debian-based image.

## Things that are not licences but limit where an app can go

- The Mac app reads two private system interfaces, the audio capture
  permission check and the responsible-process lookup. That is fine for an
  app people download. The Mac App Store does not accept it.
- Recording people and remembering voices are covered by law in most places.
  See [docs/consent.md](docs/consent.md).
