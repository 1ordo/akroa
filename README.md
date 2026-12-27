<p align="center">
  <img src="server/app/static/mark.svg" width="84" alt="The Akroa mark, an A with a dot">
</p>

<h1 align="center">Akroa</h1>

<p align="center">
  A meeting recorder that runs on your own machine.<br>
  One button records. Your server writes the transcript, the points, and what is worth remembering.
</p>

<p align="center">
  <a href="docs/install.md">Install</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="docs/known-issues.md">Known issues</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

![One recording on the web page: the points on top, the transcript with speakers below](docs/screens/web-recording.png)

Akroa records a meeting from a Mac, an iPhone, an Android phone or a
browser tab. A server you run turns the sound into a transcript with
speakers, a short list of points, and a small memory of people, decisions,
promises and dates. An assistant such as Claude can read the result through
a read-only MCP.

The speech model and the language model run on your hardware. No recording,
transcript or name goes to anyone else unless you point it there yourself.

## Who it is for

- People who sit in many meetings and want the decisions and promises
  written down without typing.
- People who may not, or will not, send recordings to a cloud service.
- People who work with several companies and need each one's notes kept
  apart.
- People who already run a model at home or at work and want it to do
  something useful.

It is for one person per server. There are no accounts and no teams.

## What it does

- **Records with one click.** On a Mac it takes the microphone and the call
  app as two tracks and cancels the echo between them. On a phone it keeps
  recording with the screen off.
- **Knows who spoke.** It splits speakers, and names the voices you chose to
  remember.
- **Writes points you can check.** Every point and every fact names the
  line it came from.
- **Keeps Work and Private apart.** No model reads a Private recording. A
  call that sounds personal is held and asks you first.
- **Remembers only what you approve.** New people and facts wait in Review.
  Health, money, family, religion and politics are dropped.
- **Forgets for real.** Delete removes sound, words, points and facts, from
  the database and from every backup.
- **Speaks more than one language.** Built and used with Arabic and English
  in the same meeting.
- **Lets your assistant read it.** A read-only MCP for Claude and others,
  and an API with its own tokens.

## What it looks like

All pictures show made-up people and companies.

### The web page

| A long call | Memory |
|---|---|
| ![A weekly call with nine points across two companies](docs/screens/web-weekly.png) | ![People, facts and words the server remembers](docs/screens/web-memory.png) |

| Review | Connect |
|---|---|
| ![New people and facts wait for a yes](docs/screens/web-review.png) | ![The page that links Claude, the API and the phone apps](docs/screens/web-connect.png) |

### Mac

![The Mac app's list of recordings with the points of one](docs/screens/mac-recordings.png)

<p>
  <img src="docs/screens/mac-menu-bar.png" height="24" alt="The menu bar while recording">
  &nbsp;&nbsp;
  <img src="docs/screens/mac-pill.png" height="66" alt="The floating pill while recording">
</p>

### iPhone and Android

![The iPhone and Android apps: the record button and one recording on each](docs/screens/phones.png)

Each screen on its own is in [docs/apps.md](docs/apps.md).

## Try it in two minutes

The demo fills a throwaway server with made-up meetings. It needs
[uv](https://docs.astral.sh/uv/) and no model:

```bash
git clone https://github.com/1ordo/akroa.git
```

```bash
cd akroa/server && uv run python scripts/demo.py
```

It prints the address and where to find the sign-in token. Everything it
makes sits in a temporary folder.

## Install it

[docs/install.md](docs/install.md) goes from nothing to a first transcript.
It covers a machine with no GPU, with an NVIDIA GPU, with an AMD Ryzen AI
chip, and a Mac, with Docker or without.

The short version, for a Linux machine with Docker and no GPU:

```bash
git clone https://github.com/1ordo/akroa.git && cd akroa/deploy
```

```bash
cp .env.example .env && chmod 600 .env
```

Fill in the two tokens, set
`COMPOSE_FILE=compose.yaml:compose.cpu.yaml:compose.ollama.yaml`, fetch the
speech models, and start it:

```bash
../speech/scripts/fetch_models.sh
```

```bash
docker compose up -d --build
```

Then build the [apps](docs/apps.md) and pair them with the QR code on the
Connect page.

## How it works

```mermaid
flowchart LR
  A[Mac, iPhone, Android,<br>browser tab] -->|sound| S[Server]
  S -->|each track| P[Speech service]
  P -->|each piece| T[Transcription model]
  S -->|transcript| L[Language model]
  S --> W[Web page]
  S --> M[MCP and API]
```

| Part | Folder | What it does |
|---|---|---|
| Server | [`server/`](server/README.md) | Takes recordings, keeps the database, serves the web page, the API and the MCP |
| Speech service | [`speech/`](speech/README.md) | Cuts the sound, tells speakers apart, skips music, calls the transcription model |
| Mac app | [`mac/`](mac/README.md) | Menu bar recorder for the microphone and one call app |
| iPhone app | [`ios/`](ios/README.md) | Recorder with a lock screen timer and a widget |
| Android app | [`android/`](android/README.md) | Recorder that works with the screen off |
| Browser extension | [`extension/`](extension/README.md) | Records a Meet or Teams tab through the Mac app |
| Install files | [`deploy/`](deploy/README.md) | Compose files and the update scripts |

The transcription model and the language model are yours to choose. Any
server with the OpenAI-style routes works. The install guide names the ones
that were tried.

## Privacy

These rules are in code. No answer from a model changes them.

- A Private recording never reaches a model, the memory, Slack or the MCP.
- Nobody is remembered until you say yes. A voice is remembered only when
  you name the person and ask for it, and what is kept is a list of
  numbers, never sound.
- Sound is deleted after 14 days unless you keep it.
- The logs hold counts and timings. They hold no words, names or tokens.
- The server listens on `127.0.0.1`. You decide what stands in front of it.

Recording other people is covered by law in most places. Read
[docs/consent.md](docs/consent.md) before you record anyone.

## Contributing

Pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to
set up each part and what a good change looks like. Security problems go
through [SECURITY.md](SECURITY.md), not through an issue.

The tests:

```bash
cd server && uv run pytest
```

```bash
cd mac && swift test
```

```bash
cd android && ./gradlew :core:test
```

## Forks

Forks are welcome. Give yours its own name and icon, say that it is based
on Akroa with a link here, and keep it free like this one.

## Licence

Akroa is free to use and to change, at home or at work. You may publish
your own version if you say it is based on Akroa. You may not sell it,
or charge for hosting or supporting it. The exact terms are Apache 2.0 with
the Commons Clause, in the [LICENSE](LICENSE) file.

What Akroa is built from, with every licence, is in
[THIRD_PARTY.md](THIRD_PARTY.md). Parts of the Mac app are adapted from MIT
projects, credited in
[mac/THIRD_PARTY_NOTICES.md](mac/THIRD_PARTY_NOTICES.md).
