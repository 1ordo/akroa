# SPDX-License-Identifier: LicenseRef-Akroa
"""The whole path with real sound, and nobody recorded.

A test browser with its own throwaway profile loads this extension unchanged.
A stand-in meeting page is served on this computer under the name
meet.google.com, so nothing is asked of Google. It plays a generated 880 Hz
tone as "the other people". A second tab plays a 1320 Hz tone as "music".
The Mac app's own code listens for the extension with the microphone closed
(`--tab-check`), records what the extension hands over, and reports by
frequency what is on the app track.

    cd extension/tests
    uv run --with playwright python e2e.py --app <path to the MenuBarApp binary> --out <folder>

It needs a Chromium that still takes --load-extension (Playwright's own, not
Google Chrome), and openssl for a certificate that lives a day.
"""

import argparse
import hashlib
import http.server
import json
import os
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent
EXTENSION = HERE.parent
CODE = "TESTS-TESTS-TESTS-TESTS"
MEET_HZ, MUSIC_HZ = 880, 1320


def extension_id(folder: Path) -> str:
    """The id Chromium gives an unpacked extension: a hash of its folder."""
    digest = hashlib.sha256(str(folder).encode()).hexdigest()[:32]
    return "".join(chr(ord("a") + int(c, 16)) for c in digest)


def serve(folder: Path, cert: Path, key: Path) -> int:
    class Pages(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(folder), **kwargs)

        def do_GET(self):
            # A meeting's address is a code, not a file name.
            if self.path.split("?")[0] == "/abc-defg-hij":
                self.path = "/meeting.html" + ("?" + self.path.split("?")[1] if "?" in self.path else "")
            return super().do_GET()

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server.server_address[1]


def certificate(folder: Path):
    cert, key = folder / "cert.pem", folder / "key.pem"
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-keyout", str(key), "-out", str(cert),
         "-subj", "/CN=meet.google.com", "-addext", "subjectAltName=DNS:meet.google.com,DNS:music.test"],
        check=True, capture_output=True)
    return cert, key


def tab_check(app: str, port: int, work: Path, name: str, seconds: int = 60, minimum: int = 0):
    out, ready = work / f"{name}.json", work / f"{name}.ready"
    for path in (out, ready):
        path.unlink(missing_ok=True)
    process = subprocess.Popen([app, "--tab-check", "--port", str(port), "--code", CODE, "--seconds", str(seconds),
                                "--frequencies", f"{MEET_HZ},{MUSIC_HZ}", "--out", str(out), "--ready", str(ready),
                                "--minimum", str(minimum)])
    deadline = time.time() + 10
    while not ready.exists():
        if time.time() > deadline or process.poll() is not None:
            raise SystemExit("the app's check did not start listening")
        time.sleep(0.1)
    return process, out


def wait_for(read, want, what, seconds=15):
    deadline = time.time() + seconds
    while time.time() < deadline:
        value = read()
        if want(value):
            return value
        time.sleep(0.25)
    raise SystemExit(f"timed out waiting for {what}; last value: {read()!r}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, help="the MenuBarApp binary, or Akroa inside the app bundle")
    parser.add_argument("--out", required=True, help="folder for pictures and results")
    parser.add_argument("--port", type=int, default=49610, help="a port for the test link, not the app's own")
    parser.add_argument("--browser", help="a Chromium binary to use instead of the one Playwright expects")
    args = parser.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="akroa-e2e-"))
    cert, key = certificate(work)
    pages = serve(HERE / "pages", cert, key)
    ext_id = extension_id(EXTENSION)
    checks = []

    def check(name, ok, detail=""):
        checks.append((name, bool(ok), detail))
        print(("ok   " if ok else "FAIL ") + name + (f"  [{detail}]" if detail else ""), flush=True)

    with sync_playwright() as p:
        context = p.chromium.launch_persistent_context(
            str(work / "profile"), headless=True,
            # The test tool mutes a headless browser by itself, and a muted tab is
            # captured as silence. Sound goes to a device that isn't there instead,
            # so nothing is played through the speakers.
            ignore_default_args=["--mute-audio"],
            **({"executable_path": args.browser} if args.browser else {"channel": "chromium"}),
            viewport={"width": 900, "height": 600}, color_scheme="dark",
            args=[
                f"--disable-extensions-except={EXTENSION}", f"--load-extension={EXTENSION}",
                # The meeting site's name leads to this computer, for this browser only.
                f"--host-resolver-rules=MAP meet.google.com 127.0.0.1:{pages}, MAP music.test 127.0.0.1:{pages}",
                "--ignore-certificate-errors",
                # The test can't press the toolbar button, which is what normally
                # lets an extension ask for a tab's sound. This flag stands in for
                # that press, for this extension only.
                f"--allowlisted-extension-id={ext_id}",
                "--disable-audio-output",
            ])
        worker = context.service_workers[0] if context.service_workers else context.wait_for_event("serviceworker")
        check("the extension loaded with the id the test expects", ext_id in worker.url, worker.url)
        worker.evaluate("([code, port]) => chrome.storage.local.set({ code, port })", [CODE, args.port])

        def session():
            return worker.evaluate("() => chrome.storage.session.get(['tabs', 'recording'])")

        def popup_for(tab_id):
            page = context.new_page()
            page.set_viewport_size({"width": 320, "height": 420})
            # The popup asks which tab is in front. Opened as a page, it would be
            # in front itself, so the answer is given for it.
            page.add_init_script(f"chrome.tabs.query = async () => [{{ id: {tab_id} }}];")
            page.goto(f"chrome-extension://{ext_id}/src/popup.html")
            page.wait_for_selector("#view > *")
            return page

        def shot(page, name):
            page.wait_for_timeout(350)
            height = page.evaluate("document.body.scrollHeight")
            page.set_viewport_size({"width": 320, "height": height})
            page.screenshot(path=str(out / f"{name}.png"))

        # --- a tab that is not a meeting
        music = context.new_page()
        music.goto("https://music.test/music.html")
        music.click("#play")
        check("a page that is not a meeting site tells the extension nothing", session().get("tabs", {}) == {})

        # --- the meeting tab, before and after joining
        meeting = context.new_page()
        meeting.goto("https://meet.google.com/abc-defg-hij")
        tabs = wait_for(lambda: session().get("tabs", {}), lambda t: len(t) == 1, "the meeting tab to report")
        tab_id = int(next(iter(tabs)))
        check("the waiting room is not taken for a call", tabs[str(tab_id)] == {"service": "meet", "inCall": False}, str(tabs))
        check("no badge before the call", worker.evaluate("id => chrome.action.getBadgeText({ tabId: id })", tab_id) == "")

        # --- with the app off
        popup = popup_for(tab_id)
        popup.wait_for_selector("text=Akroa isn't answering")
        check("with the app off, the popup says so and offers no Record button", popup.locator("button.go").count() == 0)
        shot(popup, "popup-app-off")
        popup.close()

        process, result_file = tab_check(args.app, args.port, work, "record")
        popup = popup_for(tab_id)
        popup.wait_for_selector("text=No call yet")
        shot(popup, "popup-no-call-yet")
        popup.close()

        meeting.click("#join")
        wait_for(lambda: session()["tabs"][str(tab_id)]["inCall"], lambda v: v is True, "the call to be noticed")
        badge = worker.evaluate("id => chrome.action.getBadgeText({ tabId: id })", tab_id)
        check("joining is noticed and marked on the button", badge == "•", badge)
        time.sleep(3)
        check("noticing a call starts nothing", session().get("recording") is None)

        # --- record, by the button
        popup = popup_for(tab_id)
        popup.wait_for_selector("text=Call is on")
        shot(popup, "popup-call-is-on")
        popup.click("button[data-mode='private']")
        shot(popup, "popup-private")
        popup.click("button[data-mode='work']")
        popup.click("button.go")
        popup.wait_for_selector("text=Recording Google Meet", timeout=15000)
        recording = session()["recording"]
        check("Record starts a recording of that tab, as Work", recording["tabId"] == tab_id and recording["mode"] == "work", str(recording))
        check("the button shows REC on that tab", worker.evaluate("id => chrome.action.getBadgeText({ tabId: id })", tab_id) == "REC")
        time.sleep(5)
        heard = worker.evaluate("() => chrome.runtime.sendMessage({ target: 'offscreen', type: 'level' })")["level"]
        check("the popup's meter sees the tab's sound", 0.2 < heard < 0.3, str(round(heard, 3)))
        shot(popup, "popup-recording")
        popup.click("button.stop")
        wait_for(lambda: session().get("recording"), lambda v: v is None, "the recording to end")
        process.wait(timeout=20)
        result = json.loads(result_file.read_text())
        (out / "record.json").write_text(json.dumps(result, indent=2))
        tones = result.get("tone_dbfs", {})
        check("the app made one call recording named Google Meet",
              result.get("recordings") == 1 and result.get("apps") == ["Google Meet"] and result.get("source") == "call", str(result.get("apps")))
        check("about as long as it ran", 4.5 <= result.get("app_track_seconds", 0) <= 9, str(result.get("app_track_seconds")))
        with_music = tones.get(str(MUSIC_HZ), 0)
        check("the meeting's tone is on the app track", tones.get(str(MEET_HZ), -200) > -20, f"{tones.get(str(MEET_HZ))} dBFS")
        check("the music tab's tone is far below it", with_music < tones.get(str(MEET_HZ), -200) - 30, f"{with_music} dBFS")
        check("the microphone was never opened", result.get("mic_track_peak") == 0, str(result.get("mic_track_peak")))
        check("the tab's sound was let go", worker.evaluate("async () => (await chrome.runtime.getContexts({ contextTypes: ['OFFSCREEN_DOCUMENT'] })).length") == 0)
        popup.close()

        # --- a personal call: one press stops it, keeps it Private and held on
        # the Mac, and turns the offer off for this call
        process, result_file = tab_check(args.app, args.port, work, "personal")
        popup = popup_for(tab_id)
        popup.click("button.go")
        popup.wait_for_selector("text=Recording Google Meet", timeout=15000)
        time.sleep(3)
        popup.click("text=Personal call: stop and keep it Private")
        wait_for(lambda: session().get("recording"), lambda v: v is None, "the personal recording to end")
        process.wait(timeout=20)
        result = json.loads(result_file.read_text())
        (out / "personal.json").write_text(json.dumps(result, indent=2))
        check("\"Personal call\" ends the recording as Private, held on the Mac",
              result.get("recordings") == 1 and result.get("mode") == "private" and result.get("held") is True,
              f"{result.get('mode')} held={result.get('held')}")
        popup.close()
        # The app's check ends with its recording; the next one listens with
        # the shortest length set, for the check after this.
        process, result_file = tab_check(args.app, args.port, work, "short", minimum=15)
        popup = popup_for(tab_id)
        popup.wait_for_selector("text=Off for this call")
        shot(popup, "popup-off")
        time.sleep(3)  # the page reports again every 2 seconds: the dot must stay away
        check("off for this call: no dot although the call is still on",
              worker.evaluate("id => chrome.action.getBadgeText({ tabId: id })", tab_id) == "" and session()["tabs"][str(tab_id)]["inCall"] is True)
        refused = popup.evaluate("id => chrome.runtime.sendMessage({ type: 'record', tabId: id, streamId: 'x', service: 'meet', mode: 'work' })", tab_id)
        check("off for this call: a record request is refused", refused == {"ok": False, "why": "off"}, str(refused))
        popup.click("text=Turn back on")
        popup.wait_for_selector("text=Call is on")
        check("turning it back on brings the offer back", worker.evaluate("id => chrome.action.getBadgeText({ tabId: id })", tab_id) == "•")
        popup.click("button[data-mode='work']")

        # --- a recording under the shortest length is not kept
        popup.click("button.go")
        popup.wait_for_selector("text=Recording Google Meet", timeout=15000)
        time.sleep(3)
        popup.click("button.stop")
        wait_for(lambda: session().get("recording"), lambda v: v is None, "the short recording to end")
        process.wait(timeout=20)
        result = json.loads(result_file.read_text())
        (out / "short.json").write_text(json.dumps(result, indent=2))
        dropped = result.get("dropped_seconds") or []
        check("a recording of a few seconds is not kept, and the app is told",
              result.get("recordings") == 0 and len(dropped) == 1 and dropped[0] < 15, f"recordings={result.get('recordings')} dropped={dropped}")
        popup.wait_for_selector("text=Not kept: that recording was", timeout=5000)
        said = popup.inner_text("p.dropped")
        check("the popup says the recording was not kept", "shorter than 15" in said, said)
        shot(popup, "popup-not-kept")
        popup.close()

        # --- closing the meeting tab ends the recording. The music tab is closed
        # first, so this recording also says how the music's pitch reads when
        # no music is playing at all.
        music.close()
        process, result_file = tab_check(args.app, args.port, work, "closed")
        popup = popup_for(tab_id)
        popup.click("button.go")
        popup.wait_for_selector("text=Recording Google Meet", timeout=15000)
        time.sleep(3)
        meeting.close()
        process.wait(timeout=20)
        result = json.loads(result_file.read_text())
        (out / "closed.json").write_text(json.dumps(result, indent=2))
        check("closing the meeting tab ends the recording and keeps what was said",
              result.get("recordings") == 1 and result.get("app_track_seconds", 0) >= 2, f"{result.get('stops')} {result.get('app_track_seconds')} s")
        without_music = result.get("tone_dbfs", {}).get(str(MUSIC_HZ), 0)
        check("with the music playing, its pitch reads the same as with no music at all",
              abs(with_music - without_music) < 6, f"{with_music} dBFS with, {without_music} dBFS without")
        wait_for(lambda: session().get("recording"), lambda v: v is None, "the extension to notice")
        popup.close()

        # --- the other tab can't be recorded, and the wrong code gets nowhere
        process, result_file = tab_check(args.app, args.port, work, "refused", seconds=12)
        other = popup_for(tab_id + 100000)
        other.wait_for_selector("text=Not a meeting tab")
        check("a tab that is not a meeting gets no Record button", other.locator("button.go").count() == 0)
        shot(other, "popup-not-a-meeting")
        other.close()
        worker.evaluate("() => chrome.storage.local.set({ code: 'WRONG-WRONG-WRONG-WRONG' })")
        wrong = popup_for(tab_id)
        wrong.wait_for_selector("text=doesn't match")
        shot(wrong, "popup-wrong-code")
        wrong.close()
        worker.evaluate("() => chrome.storage.local.remove('code')")
        fresh = popup_for(tab_id)
        fresh.wait_for_selector("text=Pair with the Mac app")
        shot(fresh, "popup-pair")
        fresh.close()
        process.wait(timeout=20)
        result = json.loads(result_file.read_text())
        check("the wrong code started nothing in the app", result.get("recordings") == 0 and result.get("chunks") == 0, str(result))

        kept = worker.evaluate("() => chrome.storage.local.get(null)")
        check("the extension keeps a mode and a port, and no page or meeting", sorted(kept) == ["mode", "port"], str(sorted(kept)))
        gone = worker.evaluate("() => chrome.storage.session.get(['tabs', 'off', 'dropped'])")
        check("closing the tab forgets it", gone.get("tabs", {}) == {} and gone.get("off", {}) == {} and not gone.get("dropped"), str(gone))
        context.close()

    failed = [name for name, ok, _ in checks if not ok]
    print(f"\n{len(checks) - len(failed)} of {len(checks)} checks passed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
