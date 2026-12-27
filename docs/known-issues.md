# Known issues

Things that are wrong or missing today, written down so you meet them here
first. Each one says where the code is. Fixes are welcome, see
[CONTRIBUTING.md](../CONTRIBUTING.md).

## You can lose things

### Run again throws away memory you approved

On a recording's page, **Run again** with **Transcript**, or with a number of
people, hears the sound again and replaces the lines. Before it does, it
removes everything that recording added to memory:

- every fact from the recording, also the ones you kept in Review
- a person who was first noticed in this recording and in no other, even
  after you approved them, with the role and the note you typed
- a word that was first noticed in this recording, even after you taught it,
  with its meaning and company

They come back only if the model proposes them again, and then they wait in
Review for a new yes. Your note and the word's meaning do not come back.
People you typed in by hand, people whose voice you remembered, and people
another recording also backs are kept.

The removal happens when you press the button, before the sound is heard. If
the speech service is down at that moment, the old lines stay and the memory
is already gone.

The page warns that fixes made by hand to lines are lost. It does not warn
about memory. Run again with **Points**, or **Voices** with no number, does
not touch memory.

The same removal runs when you forget part of a recording. Forgetting ten
seconds drops approvals that came from the rest of it.

Where: `again()` in `server/app/api.py`, `drop_memory_of()` in
`server/app/purge.py`. No test covers approved memory surviving a run.

### A name can land on the wrong voice after Run again

A name you typed for a voice is kept by its label, "Speaker 2". When the
sound is heard again the labels can come out in another order, and nothing
checks that "Speaker 2" is still the same voice. Look at the names after a
run. Where: `settle()` in `server/app/voices.py`.

### Sound can expire before anyone transcribed it

Sound is removed 14 days after a recording, also when the recording failed
or still waits for your answer. The apps delete their own copy once the
server confirms it has the file. A recording that never got a transcript can
lose its sound that way. Set `AUDIO_DAYS` higher, or switch on **Keep the
sound** for the recording. Where: `expire_audio()` in `server/app/purge.py`.

### An update puts back the stock compose file

`deploy/apply.sh` copies each `compose*.yaml` from the new commit over the
one of the same name beside your `.env`. Changes you made inside that file are gone after the
next update. Keep your changes in a second file named in `COMPOSE_FILE`, as
[install.md](install.md) does, and they survive.

### fetch_models.sh cleans the folder it is pointed at

`speech/scripts/fetch_models.sh` removes every link, and every `.py` and
`.sh` file below the top level, in its target folder. Give it a folder of
its own. Never point it at a shared model folder or a Hugging Face cache.

## The first install

- **The stock `asr` service fits one kind of machine.** `deploy/compose.yaml`
  runs a model server for an AMD GPU. [install.md](install.md) has compose
  files for a CPU, for an NVIDIA GPU and for a model server of your own.
- **The web page waits for the model server.** In the full stack the server
  starts after the speech service, and the speech service after `asr`. A
  model server that never gets healthy keeps the web page down.
- **`SPEECH_CPUS` defaults to 8.** On a machine with fewer cores, set it in
  `.env` or the speech container may not start.
- **The transcription server cannot need a key.** The speech service sends
  no `Authorization` header to it, so hosted transcription APIs do not work.
- **Phones need HTTPS.** The release build of the Android app refuses a plain
  `http://` address. Put Tailscale or a reverse proxy in front, as
  [install.md](install.md) says.
- **The iPhone app's ids are fixed.** `dev.akroa.ios` and
  `group.dev.akroa.ios` are written in `ios/project.yml` and two Swift
  files. A build for your own Apple team needs your own ids in all of them.
- **A broken model download blocks the next run.** `fetch_models.sh` skips a
  file that is already there and then fails its checksum. Delete the file and
  run it again.
- **The updater is for Linux with systemd.** `deploy/apply.sh` and
  `deploy/auto-update.sh` need `flock`, `rsync`, GNU `df` and `stat`, and
  root. They also expect the folder layout in [update.md](update.md).

## Behaviour that surprises people

- **The prompts say the talk is Egyptian Arabic mixed with English.** That
  line is in the instructions for the points, the memory and the work check
  (`RULES` in `server/app/points.py`). `LANGUAGES` does not change it. Other
  languages still work, since the model reads the transcript it is given, but
  the hint is wrong for you. This is first on the list to fix.
- **Phones start every recording as Private, and Private is not processed.**
  Choose Work before you record, or switch the recording to Work afterwards.
- **A meeting that opens with small talk can wait for you.** The server
  listens to the first 90 seconds and asks the model whether it is work.
  Anything but a clear yes is held. `PERSONAL_CHECK=off` turns that off.
- **With no language model, a Work recording gets no transcript.** The work
  check needs the model. After five tries the recording is held. With
  `PERSONAL_CHECK=off` you get the transcript and only the points fail.
- **Recordings under 15 seconds are removed** by the apps when they end. The
  length is a setting in each app.
- **A new app token does not sign browsers out.** A browser that signed in
  keeps its session for up to 30 days. Where: `server/app/auth.py`.
- **The web list shows the newest 300 recordings.** Older ones are reached
  through search, the API or the apps.
- **A number of people does nothing with the default speaker model.** The
  Nemotron splitter finds the number itself. The request still hears the
  sound again, with the loss described at the top.
- **Only AAC in ADTS is accepted.** The API refuses wav, mp3 and m4a. The Mac
  app converts a file you import. `server/scripts/send_clip.py` converts one
  from the command line.
- **Long meetings on slow hardware can fail.** One recording is worked on at
  a time, a speech request may take an hour at most and a model call fifteen
  minutes. After five full tries the recording is marked failed.
- **A model with a small context can miss part of a transcript.** The server
  sends up to 24,000 characters in one request and has no setting for it.
- **Slack posts cannot be taken back** when a recording turns Private later.

## Security limits to know

- One app token does everything. Every device and the web page share it, and
  the pairing code holds it. There are no accounts and no way to cut off one
  device without changing the token for all.
- Wrong API and MCP tokens are not counted by the server. A public install
  needs a proxy that limits how fast one address may ask.
- The sign-in counter takes the caller's address from `X-Forwarded-For`.
  Never publish port 8790 itself.
- Copies in a bucket are not encrypted by the server. They hold transcripts,
  points, memory and the titles of Private recordings.

## Not built yet

- More than one user, teams, share links
- OAuth for the MCP, which claude.ai and the Claude phone apps need
- Signed apps, store releases, published container images
- Import of wav, mp3 and m4a on the web page and the phones
- The web page in languages other than English
- Desktop apps for Windows and Linux
- Zoom in the browser, and other meeting sites, in the extension
- One token per device, and "sign out everywhere"
- A notice that an update exists

## Limits of each platform

Each app's README has its own list: [Mac](../mac/README.md),
[iPhone](../ios/README.md), [Android](../android/README.md),
[extension](../extension/README.md), [speech](../speech/README.md).
