# Akroa for Android

One button that records the people in a room, and only while it is on. Nothing starts by
itself. Recordings stay on the phone until a server you run confirms it has them.

The app name and the application id are set in one place,
[gradle.properties](gradle.properties):

```
akroa.appName=Akroa
akroa.applicationId=app.akroa.phone
```

Licence: Apache 2.0 with the Commons Clause, so free to use and change, not to sell. See [LICENSE](LICENSE) and [NOTICE](NOTICE). No Google Play services,
no analytics, no crash reporting.

## What it does

- A big button starts and stops. While it records, a notification with a timer, Stop and
  "Forget last 10 minutes" stays up, on the lock screen too.
- A home screen widget with the same button. A quick settings tile that stops a recording.
  Android does not let a tile start the microphone, so with nothing recording the tile
  opens the app.
- Work and Private modes. Every recording starts as Private.
- A Private recording stays on the phone. It is not sent, so nothing transcribes it, until
  you press "Send to the server" on its card. A setting turns this off.
- A recording shorter than 15 seconds is removed when it ends, and the app says so. The
  length is a setting: Keep all, 5, 10, 15, 30 or 60 seconds.
- When the server did not process a recording, its card says why and takes your answer.
- Microphone only: AAC in ADTS, mono, 48 kHz, 64 kbit/s, written as it goes, with a small
  JSON file beside each recording, in private storage that is left out of cloud backup.
- A call, or another app taking the microphone, ends the recording with a notification.
  It does not start again by itself.
- After a kill or an empty battery, the next launch keeps what was written and says so.
- After 5 minutes of silence the recording ends. The next sound starts a new one, linked
  to the one before.
- "Forget last 10 minutes" removes that sound from the phone and asks the server to
  forget the same stretch of time.
- An upload queue that works offline, retries with growing waits, and uses Wi-Fi only
  unless you change it. The phone's copy is deleted only after the server answers
  `"confirmed": true`.
- A list of every recording on your server, whichever device made it, beside what this
  phone recorded, each with its state. Older ones come a page at a time.
- Search over what was said. A found line opens its recording at that line.
- A page for each recording: the points with their company, the voices, and the
  transcript in turns, Arabic lines from the right. From it you name a voice or confirm a
  guess, give the recording to a company, cut a stretch out and put it back, and run the
  points, the voices or the transcript again. A cut hides the part and keeps the sound.
- Nothing of a recording made elsewhere is stored on the phone. The page reads the server
  each time, so it needs the server to be reachable.
- Optional lock with fingerprint or PIN. English and Arabic, light and dark.
- Export from a recording's page, in the top menu: Share, Copy, or Save as PDF, with or
  without the transcript. The PDF is drawn on the phone: A4 pages with the points and the
  transcript in turns, an Arabic line from the right, and page numbers. The file sits in
  the app's cache only until the next export or the next start of the app. Memory is
  never in the notes.

## What is kept and what is sent

Two rules apply when a recording ends. Both are in Settings under "What is kept", and a
change applies from the next recording.

**The shortest length.** A recording that ends its session shorter than the setting is
removed with its sound. The app shows "Not kept: that recording was 4 seconds long,
shorter than 15." on the main screen, and as a notification when the app is not in front.
Only the recording that ends a session is measured. These are always kept:

- a part closed by 5 minutes of silence, because the session goes on,
- a part that continues an earlier one, so a short end to a long meeting stays,
- what "Forget last 10 minutes" left, and what was found after a kill.

**Private stays on this phone.** A Private recording is marked as held in the same write
that marks it finished, so the upload pass never sees it free to go. Its card says "Kept
on this phone" and offers "Send to the server" and "Delete". A recording that has not been
sent yet is held when you turn it Private, and released when you turn it back to Work, but
only if being Private was why it was held. A recording the server already has is not held:
the mode change is sent, and the server keeps it unprocessed.

The rules live in `core`: `KeepRules`, `RecordingStore.close`, `Modes.change` and `Hold`.
The file beside each recording gained `held`, `held_why` and `server_reason`. Files written
before this load as not held.

## When the server asks

The server can leave a recording unprocessed. The app shows both states, stops asking the
server about them, and sends your answer with `POST /api/v1/recordings/{id}/decision`.

| Server says | Card | Answers |
| --- | --- | --- |
| `waiting`, reason `personal` | Needs you. "This sounds personal, so it was not processed." | Process as Work, Keep as Private, Delete |
| `waiting`, reason `unsure` | Needs you. "Couldn't tell if this is work." | Process as Work, Keep as Private, Delete |
| `unprocessed` | Not processed. "It is Private, so your server holds the sound and nothing has read it. Switch it to Work to process it." | Transcribe for my eyes only, Delete |

The three answers that keep the recording go to the server at once and are not queued:
with no connection the app says so and the question stays. Delete asks first and uses the
same queued delete as every other card, so it also works offline. After an answer the card
takes the mode the answer implies. Opening the list asks the server once more about these
recordings, so an answer given on the web page shows on the phone. A state the app does not
know is shown as sent and followed as before.

## Build

You need JDK 17 and an Android SDK with platform 36 and build-tools 36.0.0. Point the
build at the SDK with a `local.properties` file in this folder:

```
sdk.dir=/path/to/android/sdk
```

Then:

```bash
./gradlew :core:test :mock-server:build :app:assembleDebug :app:lintDebug
```

The debug app is `app/build/outputs/apk/debug/app-debug.apk`. It accepts `http://`
server addresses and has test switches. The release build accepts HTTPS only and ignores
the switches.

## Signed release build

The signing key is never in this repository. The build reads a properties file from
outside it: the file named by the `AKROA_SIGNING` environment variable, or
`~/.config/akroa-android/signing.properties` when that is not set.

```
storeFile=/absolute/path/to/release.jks
storePassword=...
keyAlias=akroa
keyPassword=...
```

```bash
./gradlew :app:assembleRelease
```

The result is `app/build/outputs/apk/release/app-release.apk`. Without the properties
file the same command gives an unsigned APK.

A build made for one server can offer that server's address in Settings, so only the
token is left to enter. Nothing is saved or sent until Save is pressed:

```bash
./gradlew :app:assembleRelease -Pakroa.defaultServerUrl=https://akroa.example.org
```

Keep the key and its password safe and backed up. Android only updates an installed app
with a build signed by the same key.

## Install on a phone

Turn on Developer options and USB debugging on the phone, connect it, then:

```bash
adb install -r app/build/outputs/apk/release/app-release.apk
```

A debug build and a release build are signed with different keys. Remove one before
installing the other.

## Layout

| Folder | What is in it |
| --- | --- |
| `core/` | Plain Kotlin, no Android: file format, crash recovery, silence split, forget, modes, the keep rules, the server client, the upload pass and the answer to the server's question. All unit tests are here. |
| `app/` | The Android app: recording service, notification, widget, tile, screens. |
| `tests/mock-server/` | A small server that speaks API version 1, for tests. |
| `tests/emulator/` | Scripts that check the app on an emulator. They record a few seconds at a time as Private, so they switch both keep rules off in the debug build with `keep_all on`. |

## Server API

The app speaks version 1 of the Akroa server API. It always sends `"source":"room"`,
`"apps":[]` and one track called `mic`. With no server set, recordings stay on the phone.

One thing the contract does not define, and what the app assumes until it does:

- The page of a recording is `{server}/recordings/{client_id}`. One line in
  `core/src/main/kotlin/app/akroa/core/ServerAddress.kt`.

Pairing is in the contract, under Pairing in [docs/api.md](../docs/api.md):

- The QR code holds `{"url":"...","token":"..."}` or `akroa://pair?url=...&token=...`.
- Tapping an `akroa://pair` link on the phone opens Settings with both fields filled in.
  Nothing is saved until you press Save.

## Mock server

```bash
./gradlew :mock-server:run --args="8795 test-token"
```

It listens on this computer only. An emulator reaches it at `http://10.0.2.2:8795`.
`GET /__mock/state` shows what it holds. `POST /__mock/fail`, `/__mock/status` and
`/__mock/reset` steer it during tests. `/__mock/status` takes a `reason`, so
`{"client_id":"...","status":"waiting","reason":"personal"}` makes a recording ask.

The contract is in [docs/api.md](../docs/api.md). Five tests run the sync pass against the
real server in `server/`. They are skipped unless you name one, and they send generated
noise only:

```bash
AKROA_REAL_SERVER=http://127.0.0.1:8790 AKROA_REAL_TOKEN=your-token ./gradlew :core:test --tests '*RealServerTest'
```

The list, search, a cut and a voice's name are checked against the demo server
(`server/scripts/demo.py`), whose recordings are made up. It changes one of them and
changes it back, so never point it at a server with real recordings:

```
AKROA_DEMO_SERVER=http://127.0.0.1:8791 AKROA_DEMO_TOKEN=the-demo-token ./gradlew :core:test --tests '*ReadingTest'
```

## Emulator checks

The scripts need `adb`, a running emulator with the debug app, and for sound a Python
with `grpcio` and `grpcio-tools`:

```bash
export ANDROID_SDK_ROOT=/path/to/android/sdk
export PYTHON=/path/to/python-with-grpcio
tests/emulator/start_emulator.sh <avd name>
tests/emulator/wait_boot.sh
tests/emulator/onboard.sh
```

| Script | What it shows |
| --- | --- |
| `tone_test.sh` | A generated tone played into the microphone arrives in the file. |
| `screen_off_test.sh` | Recording goes on with the screen off. |
| `call_test.sh` | A phone call stops the recording with a message. |
| `force_stop_test.sh` | Force stop and restart keeps the file and says so. |
| `upload_test.sh` | Offline wait, upload, retry on 503, no retry on 400. Needs the mock server. |
| `forget_test.sh` | Forget removes the sound and reaches the server. Needs the mock server. |
| `silence_test.sh` | A quiet room ends a recording and sound starts a linked one. The quiet period is cut to 20 s for this check. |
| `tile_test.sh` | The tile stops a recording and never starts one. |
| `lock_test.sh` | The app lock. |

### Three rules for sound on the emulator

Found on emulator 37.1.11 on macOS. The scripts enforce all three.

1. Start the recording before injecting sound. Injecting while no app has the microphone
   open crashes the emulator.
2. Stop the recording before the injected sound ends. When an injected stream ends while
   an app still records, the emulator opens the computer's real microphone, even when
   started with `-audio none`.
3. One injection per emulator boot. Restart the emulator before recording again.

`host_mic_watch.py` watches the whole time, on macOS, whether the emulator's own process
has the computer's microphone open. If it does, the app is force-stopped at once and the
check fails.

The emulator's sound card also hands out digital silence now and then, most of all with
the screen off, and a few minutes into a recording it can stall for good. The app rightly
stops on that. Checks that are about something else set a debug-only switch,
`keep_zeros on` in `lib.sh`, so those gaps are kept. For the same reason the silence check
runs with a 20 second quiet period, `short_silence on`, where the app's own is five
minutes. Sound over minutes, and sound with the screen off, need a real phone.

## Privacy

Sound leaves the phone only for the server you set, over HTTPS. The token is encrypted
with a key in the Android Keystore. The repository holds no recordings, names, addresses
or tokens.
