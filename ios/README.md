# Akroa for iPhone

One button that records the people in a room, and only while it is on. Nothing starts by
itself. Recordings stay on the phone until a server you run confirms it has them.

It does what the [Android app](../android/README.md) does and looks the same: black, one
button, Work and Private. The recording rules, the upload queue and the server calls are
not written twice. They are the `AppCore` library of the [Mac app](../mac/README.md), which
this app uses as a local Swift package.

Licence: Apache 2.0 with the Commons Clause, so free to use and change, not to sell. See [LICENSE](LICENSE) and [NOTICE](NOTICE). No analytics, no crash reporting.

## What it does

- A big button starts and stops. The recording goes on with the screen locked or another
  app in front, and the iPhone's own orange microphone sign stays up the whole time.
- Work and Private modes. Every recording starts as Private.
- A Private recording stays on the phone. It is not sent, so nothing transcribes it, until
  you send it from its page. A setting turns this off.
- A recording shorter than 15 seconds is removed when it ends, and the app says so. The
  length is a setting: Keep all, 5, 10, 15, 30 or 60 seconds.
- When the server did not process a recording, its page says why and takes your answer.
  Switching a recording between Work and Private is on the same page.
- Microphone only: AAC in ADTS, mono, 48 kHz, written as it goes, with a small JSON file
  beside each recording.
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
- A list of every recording your server holds, whichever device made it, with a search
  through what was said. Recordings still waiting on the phone are in the same list.
- A recording's page shows its points and its transcript, Arabic and English each reading
  from their own side. The transcript reads in turns: a voice is named once for what it
  says in a row, a short answer takes one small row, and a long silence is said.
- On that page you name the voices, say which one is you, answer a guess, set the company
  of a point or of the whole recording, cut a stretch of lines out and put it back, and
  run the points, the voices or the transcript again, in a language you choose. Hold a
  line for the cut menu.
- Export from a recording's page: Share, Copy, or Save as PDF, with or without the
  transcript. The PDF is drawn on the phone, row by row, so no line is cut by the end of
  a page: A4 with the points and the transcript in turns, an Arabic line from the right,
  and page numbers. Memory is never in the notes.
- Optional lock with Face ID or the passcode. English and Arabic.

## Outside the app

- A timer with Stop on the lock screen and in the Dynamic Island, for as long as a recording
  runs. Stop works without unlocking the phone.
- A widget for the home screen and two for the lock screen. It shows Ready, or the timer and
  the mode, and its one button records or stops.
- Uploads go on after you leave the app, and after iOS has closed it. iOS carries the file,
  wakes the app when it is up, and the app confirms it and hands over the next one. "Only on
  Wi-Fi" holds for these too.
- A choice of microphone in Settings: the one the iPhone picks, or one that is connected
  now, such as a wired or USB microphone or a Bluetooth headset.

## What the iPhone does not allow

- A widget cannot open the microphone by itself. Record on the widget brings the app to
  the front and the recording starts there, so the phone has to be unlocked. Stop needs
  neither.
- iOS takes the lock screen timer down after eight hours. The recording goes on, and the
  app and the orange microphone sign still show it.
- iOS decides when an upload it carries runs. On Wi-Fi it is usually at once. In Low Power
  Mode or on a weak connection it can wait. Swiping the app away in the app switcher
  cancels it until the app is opened again.
- An app is told about a microphone only while it is connected, and it records from one at
  a time. A Bluetooth headset records in phone-call quality, so it is used only when chosen.
- No app can record a phone call or the sound of another app. A call ends the recording.

## Connect it to your server

Settings, Your server. Scan the QR code on the server's Connect page, or copy the setup
link there and press "Paste link", or type the address and the token. "Test connection"
says whether the server answers and takes the token. The token is kept in the Keychain.

## Build and put it on a phone

You need Xcode and [xcodegen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). The Xcode project is made from [project.yml](project.yml) and
is not in git.

Once, by hand:

1. Xcode, Settings, Accounts: add your Apple ID. A free one works.
2. Plug the iPhone in, unlock it, press Trust.
3. On the iPhone: Settings, Privacy & Security, Developer Mode, on. The phone restarts.

Then:

```
ios/scripts/install.sh
```

It finds your team and the phone, builds, signs and installs. The first time, the phone
asks you to trust your own Apple ID under Settings, General, VPN & Device Management.

With a free Apple ID the app stops opening after 7 days. Run the script again and it
works for another 7. Recordings on the phone stay. A paid developer account makes that a
year.

To work on it in Xcode: `cd ios && xcodegen && open Akroa.xcodeproj`, then pick your
team under Signing & Capabilities.

## The words

The English and Arabic words come from the Android app, so the two phones say the same
thing. [scripts/strings.py](scripts/strings.py) reads Android's `strings.xml` files and
writes `Localizable.strings`. What the iPhone says differently, and what only it says, is
in [strings/en.json](strings/en.json) and [strings/ar.json](strings/ar.json). After
changing words on either side:

```
python3 ios/scripts/strings.py
```

## Checking it

The rules are tested where they live: `cd mac && swift test`.

[AkroaUITests](AkroaUITests/WalkThrough.swift) taps through the app in a
simulator: first launch, the main screen, settings, the list, one recording, Copy and
Save as PDF.

```
cd ios && xcodegen
xcodebuild test -project Akroa.xcodeproj -scheme Akroa \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

The page of a recording, Copy and Save as PDF need a server. Start the demo server
(`server/scripts/demo.py`, made-up recordings) and name it:

```
TEST_RUNNER_SERVER=http://127.0.0.1:8791 TEST_RUNNER_TOKEN=its-token xcodebuild test ...
```

Without those two the walk ends at the list.

A debug build takes a few launch arguments for checks with no hands on it, listed in
[TestSwitches.swift](Akroa/TestSwitches.swift). One records a test tone in place of
the microphone, so a check never records the room. A release build has none of them.
