# The apps

Four ways to record. Each one sends to your server and keeps nothing
anywhere else. None is in an app store, so for now you build each one
yourself. The steps are short.

| App | Records | Needs |
|---|---|---|
| [Mac](../mac/README.md) | The microphone and one call app, as separate tracks | macOS 14.4, Xcode 16 or its command line tools |
| [iPhone](../ios/README.md) | The microphone | Xcode, xcodegen, an Apple ID |
| [Android](../android/README.md) | The microphone, with the screen off | JDK 17, an Android SDK |
| [Browser extension](../extension/README.md) | A Google Meet or Teams tab, through the Mac app | Chrome or Edge, and the Mac app |

Every app needs the server's address and the app token. The web page gives
both in one step.

## Pair a phone

1. Set `PUBLIC_URL` on the server to the HTTPS address your phone can reach.
2. Open the web page on a computer, sign in, and open **Connect**.
3. The page shows a QR code. In the phone app open Settings, Your server,
   and scan it.

The code holds the address and the app token, so treat a photo of it like a
password. You can also type both by hand.

## Mac

```bash
cd mac && ./scripts/build-app.sh && open build/Akroa.app
```

The app lives in the menu bar as an A with a dot. Click to start, click to
stop. The first launch asks for two permissions, the microphone and the
sound of other apps. In Settings, Server, type the address and the token.

The build is signed ad hoc, so macOS may ask for the permissions again
after each rebuild. [mac/README.md](../mac/README.md) says how to sign with
your own identity and stop that.

## iPhone

<p>
  <img src="screens/phone-ios-main.png" width="320" alt="iPhone: nothing is recorded until you press the button">
  <img src="screens/phone-ios-recording.png" width="320" alt="iPhone: the points of one recording, and who said them">
</p>

Once: add your Apple ID in Xcode, plug the phone in and trust it, and turn
on Developer Mode on the phone. Then:

```bash
brew install xcodegen
```

```bash
ios/scripts/install.sh
```

With a free Apple ID the app stops opening after 7 days. Run the script
again and it works for 7 more. The recordings on the phone stay.

The app's bundle ids start with `dev.akroa.ios`. If Xcode says the id is
taken, change it in `ios/project.yml`. See
[known issues](known-issues.md).

## Android

<p>
  <img src="screens/phone-android-main.png" width="320" alt="Android: Work or Private, chosen before you record">
  <img src="screens/phone-android-recording.png" width="320" alt="Android: points, voices and the transcript">
</p>

With `sdk.dir` set in `android/local.properties`:

```bash
cd android && ./gradlew :app:assembleDebug
```

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

The debug build accepts `http://` addresses, which helps on a home network.
A release build accepts HTTPS only and needs your own signing key.
[android/README.md](../android/README.md) has both.

## Browser extension

It records one Meet or Teams tab, and it needs the Mac app running.

1. In the Mac app: Settings, Browser, turn the switch on, copy the pairing
   code.
2. In Chrome or Edge open `chrome://extensions`, turn on Developer mode,
   press Load unpacked, and choose the `extension` folder.
3. Press the Akroa button in the toolbar and paste the code.
4. Join a call, press the button, pick Work or Private, press Record.

## Claude and other assistants

The server has a read-only MCP. The Connect page gives the command to add
it to Claude, and [connect.md](connect.md) explains what an assistant can
and cannot see. Private recordings are never there.

## Work and Private

Every app has the same two modes.

- **Work.** The recording is sent, transcribed and summarised. It can teach
  the memory, and an assistant can read it.
- **Private.** The phone and Mac apps keep a Private recording on the
  device and send nothing, until you choose to send it. On the server no
  model reads it unless you ask for that one recording.
