# The link between the browser extension and the Mac app

Version 1. The extension in `extension/` hands the Mac app the sound of one
meeting tab. This is how the two talk. The server is not involved: to the
server a tab recording is a call recording like any other.

## Where

A WebSocket at `ws://127.0.0.1:49517/`. The app opens the port only while
Settings, Browser is on. It is bound to `127.0.0.1`, so nothing on the network
can reach it.

## Who may connect

1. The `Origin` header must be `chrome-extension://` followed by an extension
   id. A web page's origin starts with `http`, so no site gets past the
   handshake. Chrome and Edge both send this origin for extension pages.
2. The first message must be `hello` with the pairing code shown in the app's
   Settings. Anything else gets `refused` and the connection is closed. The
   code is 20 characters from the system's random generator. Case, spaces and
   dashes don't count.

## Messages

Text frames are JSON. Binary frames are sound.

From the extension:

| Message | Meaning |
|---|---|
| `{"type":"hello","code":"…","version":1}` | Pair. Answered with `ready` or `refused`. |
| `{"type":"state"}` | Ask how the app is. Answered with `state`. |
| `{"type":"start","service":"meet"\|"teams","mode":"work"\|"private","rate":48000}` | Record this tab. Answered with `started` or `refused`. `mode` may be left out: the app then uses its setting for calls. |
| binary | 16-bit samples, one channel, low byte first, at `rate`. Taken only between `started` and the end. |
| `{"type":"mode","mode":"…"}` | Change the mode of the running recording. |
| `{"type":"stop"}` | End the recording. Answered with `stopped`. |

From the app:

| Message | Meaning |
|---|---|
| `{"type":"ready","recording":false,"mode":"work"}` | Paired. `recording` says whether the app is recording already. |
| `{"type":"state","recording":…,"mode":…,"feeding":…}` | The answer to `state`. |
| `{"type":"started","mode":"work"}` | The recording runs. Send sound. |
| `{"type":"refused","why":"…"}` | `code`, `busy`, `microphone`, `message` or `failed`. |
| `{"type":"stopped","why":"extension"\|"app"}` | The recording ended. On `app`, the extension lets go of the tab. |
| `{"type":"result","kept":true\|false,"seconds":3.2,"minimum":15}` | Sent once after `stopped`, when the files are closed. `kept` false means the recording was shorter than the shortest length and was removed. `seconds` and `minimum` come only then. The extension waits about a second for it and carries on without it. |
| `{"type":"mode","mode":"…"}` | The mode was changed in the app. |

## Rules the app keeps

- One recording at a time. A `start` while the app records is refused with
  `busy`.
- A connection that drops while it feeds a recording ends that recording, and
  what was recorded is kept.
- A tab recording taps no app. Its app track holds what the extension sent and
  nothing else, and the recording's list of apps holds one entry, "Google
  Meet" or "Microsoft Teams". No address and no meeting name is sent or kept.
- The microphone is opened by the app, as for any recording. The extension
  never asks for it.
