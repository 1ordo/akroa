# SPDX-License-Identifier: LicenseRef-Akroa
"""Is the server in the middle of something a restart would interrupt?

    python -m app.busy        one line; exit 0 when idle, 3 when busy

The update script asks this inside the running container, right before it
swaps the server for a new one. It only reads, through a connection that
cannot write.
"""
from __future__ import annotations

import os
import sqlite3
import sys
import time
from pathlib import Path

# A recording registered this long ago with no byte arriving since is an
# upload somebody gave up on, not one in flight.
UPLOAD_FRESH_S = 20 * 60
PART_FRESH_S = 5 * 60


def state(db_path: Path, audio_dir: Path, now: float | None = None) -> dict[str, int]:
    now = time.time() if now is None else now
    now_ms = int(now * 1000)
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=10)
    try:
        receiving = conn.execute("SELECT client_id, created_ms FROM recordings WHERE status = 'receiving'").fetchall()
        processing = conn.execute("SELECT COUNT(*) FROM recordings WHERE status = 'processing'").fetchone()[0]
        # Queued with nothing holding it and no retry timer still running: the
        # worker takes it within seconds. One that waits for the owner's answer,
        # or for a retry an hour from now, is not being processed.
        queued = conn.execute(
            "SELECT COUNT(*) FROM recordings WHERE status = 'queued' AND hold IS NULL "
            "AND (next_attempt_ms IS NULL OR next_attempt_ms <= ?)", (now_ms + 60_000,)).fetchone()[0]
    finally:
        conn.close()
    uploading = 0
    for client_id, created_ms in receiving:
        if now_ms - created_ms < UPLOAD_FRESH_S * 1000 or _bytes_arrived(audio_dir / client_id, now):
            uploading += 1
    return {"uploading": uploading, "processing": processing, "queued": queued}


def _bytes_arrived(folder: Path, now: float) -> bool:
    try:
        return any(now - p.stat().st_mtime < PART_FRESH_S for p in folder.iterdir())
    except OSError:
        return False


def main() -> int:
    data = Path(os.environ.get("AKROA_DATA_DIR", "/data"))
    found = state(data / "db" / "akroa.sqlite", data / "audio")
    if any(found.values()):
        print("busy " + " ".join(f"{k}={v}" for k, v in found.items()))
        return 3
    print("idle")
    return 0


if __name__ == "__main__":
    sys.exit(main())
