#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""Send one sound file to the server the way an app does, and wait for it.

For checking an install with a clip you are allowed to use. The file must be
AAC in ADTS, which is what the apps record. To make one from another file:

    ffmpeg -i clip.mp3 -vn -ac 1 -ar 48000 -c:a aac -b:a 64k -f adts clip.aac

Then:

    AKROA_APP_TOKEN=... python3 send_clip.py clip.aac --mode work

The token is read from the environment, or from AKROA_APP_TOKEN in the
file named by --env-file. It is never printed. Needs Python 3.9 or later and
nothing else.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request
import uuid

RATES = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]


def scan(data: bytes) -> tuple[int, int, int]:
    """Sample rate, channels and whole frames of an ADTS file."""
    pos, frames, rate, channels = 0, 0, 0, 0
    while pos + 7 <= len(data):
        head = data[pos:pos + 7]
        if head[0] != 0xFF or (head[1] & 0xF6) != 0xF0:
            raise SystemExit(f"not ADTS at byte {pos}. Convert the file first, see --help.")
        index = (head[2] >> 2) & 0x0F
        if index >= len(RATES):
            raise SystemExit("unknown sample rate in the file")
        length = ((head[3] & 0x03) << 11) | (head[4] << 3) | (head[5] >> 5)
        if length < 7 or pos + length > len(data):
            break
        rate = RATES[index]
        channels = ((head[2] & 0x01) << 2) | (head[3] >> 6)
        frames += 1
        pos += length
    if not frames:
        raise SystemExit("the file holds no sound")
    return rate, channels or 1, frames


def token_from(path: str | None) -> str:
    token = os.environ.get("AKROA_APP_TOKEN", "")
    if not token and path:
        for line in open(path, encoding="utf-8"):
            if line.startswith("AKROA_APP_TOKEN="):
                token = line.split("=", 1)[1].strip().strip('"').strip("'")
    if not token:
        raise SystemExit("no token: set AKROA_APP_TOKEN or pass --env-file")
    return token


def call(method: str, url: str, token: str, body: bytes | None = None, headers: dict | None = None):
    request = urllib.request.Request(url, data=body, method=method)
    request.add_header("Authorization", f"Bearer {token}")
    for key, value in (headers or {}).items():
        request.add_header(key, value)
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            raw = response.read()
            return response.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as error:
        raw = error.read()
        try:
            return error.code, json.loads(raw)
        except ValueError:
            return error.code, None


def main() -> int:
    parser = argparse.ArgumentParser(description="Send one ADTS AAC file as a recording and wait for the result.")
    parser.add_argument("file")
    parser.add_argument("--mode", choices=["work", "private"], required=True)
    parser.add_argument("--url", default=os.environ.get("AKROA_URL", "http://127.0.0.1:8790"))
    parser.add_argument("--env-file")
    parser.add_argument("--wait", type=int, default=900, help="seconds to wait for the result, 0 to return at once")
    args = parser.parse_args()

    token = token_from(args.env_file)
    base = args.url.rstrip("/") + "/api/v1"
    data = open(args.file, "rb").read()
    rate, channels, frames = scan(data)
    duration_ms = round(frames * 1024 * 1000 / rate)
    digest = hashlib.sha256(data).hexdigest()
    ended = dt.datetime.now(dt.timezone.utc).astimezone().replace(microsecond=0)
    started = ended - dt.timedelta(milliseconds=duration_ms)
    client_id = str(uuid.uuid4())

    status, answer = call("GET", f"{base}/health", token)
    if status != 200:
        raise SystemExit(f"health answered {status}")

    registration = {
        "client_id": client_id, "started_at": started.isoformat(), "ended_at": ended.isoformat(),
        "mode": args.mode, "source": "room", "apps": [], "previous_client_id": None,
        "tracks": [{"name": "mic", "format": "aac", "sample_rate": rate, "channels": channels,
                    "duration_ms": duration_ms, "offset_ms": 0, "bytes": len(data), "sha256": digest}],
    }
    status, answer = call("POST", f"{base}/recordings", token, json.dumps(registration).encode(),
                          {"Content-Type": "application/json"})
    if status != 201:
        raise SystemExit(f"register answered {status}: {answer}")
    status, answer = call("PUT", f"{base}/recordings/{client_id}/tracks/mic", token, data,
                          {"Content-Type": "application/octet-stream", "X-Content-SHA256": digest})
    if status != 200:
        raise SystemExit(f"track upload answered {status}: {answer}")
    status, answer = call("POST", f"{base}/recordings/{client_id}/complete", token)
    if status != 200 or not answer.get("confirmed"):
        raise SystemExit(f"complete answered {status}: {answer}")
    print(f"{client_id}  sent  {args.mode}  {duration_ms / 1000:.0f} s  {len(data)} bytes", flush=True)

    deadline, last = time.time() + args.wait, ""
    while time.time() < deadline:
        status, answer = call("GET", f"{base}/recordings/{client_id}", token)
        if status != 200:
            raise SystemExit(f"status answered {status}: {answer}")
        if answer["status"] != last:
            last = answer["status"]
            print(f"{client_id}  {last}", flush=True)
        if last in ("done", "failed", "waiting", "unprocessed"):
            # waiting: the opening check did not call it work. unprocessed: a
            # Private recording, kept and not processed. Both stay that way
            # until the owner answers on the web page.
            print(json.dumps({"client_id": client_id, "status": last, "reason": answer.get("reason"),
                              "mode": answer["mode"], "title": answer["title"], "error": answer["error"]},
                             ensure_ascii=False))
            return 1 if last == "failed" else 0
        time.sleep(3)
    return 2 if args.wait else 0


if __name__ == "__main__":
    sys.exit(main())
