# Akroa for Mac

A menu bar app for macOS that records a meeting only while its button is on.

It writes two separate tracks:

- `mic`: your microphone.
- `app`: the sound of the call apps on your list, and nothing else on the Mac.

Nothing starts by itself. A recording starts when you click the button, press
your shortcut, or click the floating pill, and at no other time.

## What you need

- macOS 14.4 or later. Listening to single apps arrived in 14.4.
- Xcode 16 or later, or the matching command line tools, for Swift 6.
- No other installs. The package has no outside dependencies.

## Build and run

```bash
cd mac
./scripts/build-app.sh
open build/Akroa.app
```

The app has no Dock icon. Look for the A with a dot in the menu bar.

- Click it to start. Click again to stop.
- Right-click or Control-click it for the menu: mode, forget, uploads, Settings.
- While it records, the dot in the icon is red and a timer runs beside it.

The first launch walks through the two permissions one at a time, microphone
first, then call app audio. macOS lists the second one under
Privacy & Security as "Screen & System Audio Recording", in the
"System Audio Recording Only" part.

## Name and bundle id

Both live in one file, [app.config](app.config). The build script
writes them into the app's Info.plist and the code reads them back from there.

A new bundle id is a new app as far as macOS is concerned. It asks for the
permissions again and starts with an empty data folder.

## Signing

`SIGN_IDENTITY=-` in `app.config` signs the app ad hoc, which needs no
certificate and is enough to run it on the Mac that built it.

Ad hoc signing has one cost. macOS ties a permission to the app's signature,
and an ad hoc signature changes with every build, so macOS can ask for the
microphone and call audio again after you rebuild.

To stop that, sign with a real identity:

1. List what you have.

   ```bash
   security find-identity -v -p codesigning
   ```

2. Put the name in `app.config`, for example
   `SIGN_IDENTITY="Apple Development: Your Name (TEAMID)"`.
3. Build again.

A free Apple ID in Xcode gives you an "Apple Development" identity: Xcode,
Settings, Accounts, Manage Certificates. To hand the app to other people you
need a paid Developer ID certificate and notarisation, which this repo does
not set up yet.

The entitlements are in
[Resources/app.entitlements](Resources/app.entitlements). The app is
not sandboxed, because the process tap and the hot key need to see other apps.

## Where things are kept

| What | Where |
| --- | --- |
| Recordings and their JSON files | `~/Library/Application Support/<bundle id>/Recordings` |
| Server calls still to be made | `~/Library/Application Support/<bundle id>/pending-server-ops.json` |
| Settings | the app's user defaults |
| Server token | the login Keychain |

Each recording is two AAC files in ADTS, mono, 64 kbit/s, and one JSON file
with the times, mode, apps and upload state. The files are written as the
recording goes and flushed to disk every two seconds, so a force quit or a
power cut loses at most the last moments. The next launch finds the recording,
repairs the end of each file, keeps it and says so in the menu.

Settings, Server has an "Open Recordings Folder" button.

## Server

Without a server, recordings stay on the Mac.

With one, type its address and token in Settings, Server. Recordings then
upload in the background. The upload queue works offline, waits longer after
each failure, and carries on after a restart. A recording is deleted from the
Mac only after the server answers `"confirmed": true` for it.

A recording made while no server was set stays on the Mac when you add one.
The app marks it as held, and the upload queue skips it. Send it yourself from
the Recordings window, or leave it where it is.

The Recordings window (menu, Recordings…) lists every recording the Mac still
has a record of and, when a server is set, every recording that server holds,
whichever device made it. Pick one to read its points and its transcript, which
the app asks the server for. They are kept in memory only. Import… in that window, or
opening a sound file with the app, brings the file in as a Private recording
without recording anything.

To set the server without the Settings window, quit the app and run:

```bash
printf '%s' "$TOKEN" | build/Akroa.app/Contents/MacOS/Akroa --connect https://akroa.example.com
```

The token comes from standard input, so it is in no argument and no shell
history. The command asks the server first and changes nothing if the address
or the token is wrong.

The app speaks version 1 of the API. A small mock of it is in the tests
folder, and you can run it by hand to point the app at:

```bash
cd mac
swift run mock-server 8787 test-token
```

Then set the address to `http://127.0.0.1:8787` and the token to `test-token`.
The mock keeps everything in memory and forgets it when stopped.

The contract is in [docs/api.md](../docs/api.md). Four tests run the upload
queue against the real server in `server/`. They are skipped unless you name
one, and they send generated tones only:

```bash
AKROA_REAL_SERVER=http://127.0.0.1:8790 AKROA_REAL_TOKEN=your-token swift test --filter RealServerTests
```

## What is kept and what is sent

Two rules in Settings, General, both on from the start:

- A recording shorter than 15 seconds is removed when it ends, and the app
  says so. Only a recording that ends the session is judged: a short last
  piece of a long meeting stays. The length can be changed or turned off.
- A Private recording stays on this Mac. It is marked held the moment it
  ends, so the upload queue never sees it, and nothing transcribes it. The
  Recordings window can send it or delete it. Turning it to Work sends it.

The server has its own check for what reaches it. A Work recording whose
opening sounds personal, or that the server can't place, is not processed.
The Recordings window marks it "Needs you" and asks: Process as Work, Keep as
Private, or Delete. A Private recording that was sent is kept unprocessed
there, with "Transcribe for my eyes only" and Delete. Its card says so and
names the other way out: switch it to Work, and the server processes it.

A sound file brought in with Import starts as Private, so it lands in that
state. After a switch between Work and Private the window drops the server's
earlier answer and asks again, so the card always shows what the server
holds now.

## Companies

The server keeps the owner's own list of companies. When it has one, the
Recordings window shows it:

- a row of company names above the list filters it to recordings with a point
  about that company;
- each recording names the companies its points are about;
- each point has a small menu to set its company or clear it, and the Points
  heading has one for the whole recording. A company set here is kept when
  the points are made again.

Companies, words and what they mean are added on the server's web page.

## Voices

A server that tells voices apart sends the voices of each Work recording. The
Recordings window lists them above the transcript:

- each voice has a menu to say whose it is: the owner, or one of the people
  kept on the server. That names the voice in this recording and keeps
  nothing of the voice;
- "Remember this voice" in the same menu keeps a sample, so the server can
  name that person in later recordings. The app sends that only when the
  owner picks it, and only for a Work recording. Only remember a voice when
  that person agrees;
- a small wave beside a name means the server knew the voice, or that this
  recording gave it a sample;
- when the server is not sure, the app asks "Speaker 3 sounds like Sam." with
  Yes and No. Until the owner answers, the voice stays unnamed.

People, and the voices remembered for each, are managed on the server's web
page, where each sample can be removed. A Private recording shows no voices.
The method and its measured errors are in `docs/voices.md`.

## Meetings in a browser tab

A call in a desktop app is recorded by tapping that app. A call in a browser
tab can't be done that way: the browser plays every tab through one process,
so "Include a Browser for This Recording" in the menu also hears music or
video in its other tabs.

For Google Meet and Microsoft Teams in Chrome or Edge, the extension in
[`extension/`](../extension/README.md) hands over the sound of the one tab you
press Record on. Turn it on in Settings, Browser, and paste the pairing code
shown there into the extension. The app then listens on `127.0.0.1` only. A
tab recording has your microphone and that tab, taps no app, and needs no
permission to record other apps. The messages between the two are in
[docs/browser-link.md](../docs/browser-link.md).

`Akroa --tab-check` runs the same listener with the microphone closed and
reports by frequency what a tab sent. The extension's end-to-end test uses it.

## Tests

```bash
cd mac
swift test
```

The suite covers the ADTS writer and repair, the timeline, the split on
silence, the call app list, a whole recording session fed with generated
sound, the echo canceller, crash recovery, forget, the upload queue, and a
round trip against the mock server. It never opens the microphone.

### Check with real sound

```bash
cd mac
./scripts/sound-check.sh
```

This builds two tiny apps that each play a quiet tone for a few seconds.
One is on the allowed list and the other is not, then they swap. The app's own
capture code records the `app` track with the microphone closed, measures both
tones, prints the levels and deletes what it captured. Only the allowed app's
tone should be near -20 dBFS.

```bash
./scripts/sound-check.sh --music
```

The same with one tone while your own music app plays. The line
`everything_else_dbfs` shows how much of the music reached the track. It
should stay near -65 or below.

### Pictures of the windows

```bash
cd mac
swift build
"$(swift build --show-bin-path)/MenuBarApp" --snapshots /path/to/folder
```

Renders Settings, the first launch steps and the pill to PNG files, in light
and dark, without showing anything on screen.

## Layout

```
mac/
  app.config              name, bundle id, version, signing identity
  Package.swift
  Resources/              entitlements
  scripts/                build-app.sh, sound-check.sh
  Sources/AppCore/        capture, files, queue, forget, echo canceller
  Sources/MenuBarApp/     menu bar item, pill, Settings, first launch
  Tests/AppCoreTests/     unit tests
  Tests/MockServer/       the mock of the server API
  Tests/MockServerCLI/    runs the mock by hand
  Tests/TonePlayer/       the tone app used by the sound check
```

## Licence

Free to use and change, not to sell: Apache 2.0 with the Commons Clause,
see [LICENSE](LICENSE). Notices for the MIT projects this one
learned from are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
