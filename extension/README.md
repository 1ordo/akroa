# Browser extension

Records a Google Meet or Microsoft Teams call that runs in a browser tab, in
Chrome or Edge on a Mac. The extension takes the sound of that one tab and
hands it to the Mac app, which adds your microphone and does everything else
it does for any recording: Work or Private, upload, transcript, points.

Music or video in another tab is not recorded, because the browser gives the
extension one tab and nothing else.

## What it does and doesn't do

- It records only after you press the toolbar button on the meeting tab and
  then Record. The browser itself refuses to hand over a tab's sound without
  that press.
- It notices when a call is on in a Meet or Teams tab and puts a dot on its
  button. That is an offer. Nothing starts from it.
- "Personal call: turn off for this call" removes the dot and the Record
  button for that tab until you leave the call. Pressed during a recording, it
  makes the recording Private and ends it.
- It works on four hosts: `meet.google.com`, `teams.microsoft.com`,
  `teams.live.com` and `teams.cloud.microsoft`. On any other page the popup
  has no Record button.
- It keeps the pairing code, the last mode and nothing else. No addresses, no
  meeting names, no list of calls. Which tabs have a call on is held in memory
  and is gone when the browser closes.
- It takes sound only. No picture of the tab.
- It talks to `127.0.0.1` and to nothing on the network.

## How it reaches the app

A WebSocket to port 49517 on this computer. The app listens only while
Settings, Browser is switched on, only on `127.0.0.1`, only to extension
pages, and it hears nothing before the pairing code. The messages are in
[docs/browser-link.md](../docs/browser-link.md).

## Try it

1. Build the Mac app from this branch and open it. In Settings, Browser, turn
   the switch on and copy the pairing code.
2. In Chrome or Edge open `chrome://extensions` (`edge://extensions`), turn on
   Developer mode, press Load unpacked and choose this folder.
3. Press the Akroa button in the toolbar and paste the code.
4. Open a Meet or Teams call. Once you are in, the button shows a dot.
5. Press the button, pick Work or Private, press Record. The button shows REC
   and the Mac's menu bar shows the recording, named after the site.
6. Stop from the popup or from the Mac. Closing the tab also ends it.

The first recording makes macOS ask for the microphone under the app's name.
It does not ask for the permission to record other apps: a tab recording taps
no app.

## Tests

```bash
node --test tests/detect.test.js
```

The rules for telling a meeting site and a call from everything else.

```bash
cd tests && uv run --with playwright python e2e.py --app "$(cd ../../mac && swift build --show-bin-path)/MenuBarApp" --out /tmp/akroa-e2e
```

The whole path with real sound and nobody recorded. A test browser with a
throwaway profile loads the extension unchanged. A stand-in meeting page,
served on this computer under the name `meet.google.com`, plays a generated
tone as the other people. A second tab plays another tone as music. The Mac
app's own code listens with the microphone closed and reports by frequency
what ended up on the app track. Pass `--browser <path>` to use a Chromium you
already have. Google Chrome itself no longer loads an extension from the
command line, so the test needs Chromium or Chrome for Testing.

What the test can't do: press the real toolbar button (a flag stands in for
that press), and join a real Meet or Teams call. How a call is recognised on
the real sites is checked by its rules only, see `src/detect.js`.

## Layout

| File | What |
|---|---|
| `manifest.json` | Permissions: `tabCapture`, `offscreen`, `storage`, `activeTab`, and the four hosts |
| `src/detect.js` | Which site a page is, and whether a call is on |
| `src/content.js` | Runs on the four hosts and reports "call on" or "call off" |
| `src/background.js` | Badge, state, and the popup's buttons |
| `src/popup.*` | The popup |
| `src/offscreen.*`, `src/pcm-worklet.js` | Hold the tab's sound and send it |
| `src/link.js` | The WebSocket and the pairing |

## Licence

Free to use and change, not to sell: Apache 2.0 with the Commons Clause. See `LICENSE`.
