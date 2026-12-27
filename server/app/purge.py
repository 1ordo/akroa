# SPDX-License-Identifier: LicenseRef-Akroa
"""Everything that removes things: delete, forget, Work to Private, old sound.

Each function here takes an open transaction and leaves the database in a
state where the removed thing is gone from every table. The caller commits and
then calls `after_purge`, which rewrites the file and the backups so the text
is gone from the disk as well.
"""
from __future__ import annotations

import json
import logging

from . import adts, companies, voices
from .db import Database, Tx
from .store import AudioStore
from .text import now_ms

log = logging.getLogger("akroa.purge")

MAX_FORGET_MS = 24 * 3600 * 1000


def _drop_lines(t: Tx, client_id: str, where: str = "", args: tuple = ()) -> int:
    """Deletes transcript lines and their search entries. Facts that point at
    a deleted line go with it (foreign key)."""
    ids = [r[0] for r in t.all(f"SELECT id FROM segments WHERE client_id = ? {where}", (client_id, *args))]
    for chunk in (ids[i:i + 500] for i in range(0, len(ids), 500)):
        marks = ",".join("?" * len(chunk))
        t.execute(f"DELETE FROM lines_fts WHERE rowid IN ({marks})", tuple(chunk))
        t.execute(f"DELETE FROM segments WHERE id IN ({marks})", tuple(chunk))
    return len(ids)


def drop_memory_of(t: Tx, client_id: str) -> None:
    """Removes everything this recording added to memory: its facts, its part
    in why a person is known, the people nothing else backs, and the words it
    proposed."""
    t.execute("DELETE FROM facts WHERE client_id = ?", (client_id,))
    t.execute("DELETE FROM person_evidence WHERE client_id = ?", (client_id,))
    t.execute(
        "DELETE FROM people WHERE origin = 'recording' "
        "AND NOT EXISTS (SELECT 1 FROM person_evidence e WHERE e.person_id = people.id)"
    )
    t.execute("DELETE FROM words WHERE origin_client_id = ?", (client_id,))


def delete_recording(t: Tx, audio: AudioStore, client_id: str) -> bool:
    """Removes a recording completely and remembers only that its id is dead."""
    if t.one("SELECT 1 FROM recordings WHERE client_id = ?", (client_id,)) is None:
        return False
    # Sound first: if the machine dies between the two, a folder nobody owns is
    # swept at the next start. The other order could leave sound behind a row
    # that says it is gone.
    audio.remove_recording(client_id)
    _drop_lines(t, client_id)
    drop_memory_of(t, client_id)
    voices.drop_of_recording(t, client_id)      # the voice samples it gave go with it
    t.execute("DELETE FROM recordings WHERE client_id = ?", (client_id,))
    # A later part of the same session pointed back at this one. That pointer goes too.
    t.execute("UPDATE recordings SET previous_client_id = NULL WHERE previous_client_id = ?", (client_id,))
    t.execute("INSERT OR REPLACE INTO tombstones(client_id, deleted_ms) VALUES(?, ?)", (client_id, now_ms()))
    return True


def make_private(t: Tx, client_id: str, process: bool = True) -> None:
    """Turns a recording Private. Memory from it goes either way.

    `process` False is the rule "Private is not processed": everything that
    processing made goes too (the lines, the points, the title it was given,
    the names of its voices) and the recording is held until its owner asks
    for a transcript. A Private recording belongs to no company, and it gives
    nothing to voices: the samples it gave go, and so do its voice matches."""
    drop_memory_of(t, client_id)
    companies.drop_tags(t, client_id)
    voices.drop_of_recording(t, client_id)
    if process:
        t.execute("UPDATE recordings SET mode = 'private', need_memory = 0, need_check = 0, hold = NULL, "
                  "attempts = 0, next_attempt_ms = NULL WHERE client_id = ?", (client_id,))
        return
    _drop_lines(t, client_id)
    t.execute("DELETE FROM points WHERE client_id = ?", (client_id,))
    t.execute("DELETE FROM speakers WHERE client_id = ?", (client_id,))
    t.execute(
        "UPDATE recordings SET mode = 'private', need_memory = 0, need_check = 0, hold = 'private', private_allowed = 0, "
        "title = NULL, error = NULL, need_transcribe = 1, need_points = 1, generation = generation + 1, "
        "attempts = 0, next_attempt_ms = NULL, processed_ms = NULL, "
        "status = CASE WHEN status = 'receiving' THEN 'receiving' ELSE 'queued' END WHERE client_id = ?", (client_id,))


def make_work(t: Tx, client_id: str) -> None:
    """Turns a recording Work because its owner said so. That is an answer to
    "work or personal", so the opening check never runs on it."""
    row = t.one("SELECT status FROM recordings WHERE client_id = ?", (client_id,))
    status = "queued" if row["status"] == "done" else row["status"]
    t.execute(
        "UPDATE recordings SET mode = 'work', need_memory = 1, need_check = 0, need_voices = 1, hold = NULL, status = ?, "
        "attempts = 0, next_attempt_ms = NULL WHERE client_id = ?", (status, client_id))


def apply_windows(t: Tx, audio: AudioStore, client_id: str, windows: list[tuple[int, int]]) -> str:
    """Removes the stretches `windows` (wall-clock ms) from one recording.
    Returns "untouched", "cut" or "deleted". Safe to call again with the same
    windows: what is already gone is skipped."""
    rec = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
    if rec is None:
        return "untouched"
    touching = [(a, b) for a, b in windows if b > rec["started_ms"] and a < rec["ended_ms"]]
    if not touching:
        return "untouched"
    if any(a <= rec["started_ms"] and b >= rec["ended_ms"] for a, b in touching):
        delete_recording(t, audio, client_id)
        return "deleted"

    for track in t.all("SELECT * FROM tracks WHERE client_id = ? AND received = 1", (client_id,)):
        cuts = json.loads(track["cuts"])
        origin = rec["started_ms"] + track["offset_ms"]
        file_ranges: list[tuple[float, float]] = []
        for a, b in touching:
            start, end = max(0, a - origin), b - origin
            if end <= start:
                continue
            for x, y in adts.remaining(start, end, cuts):
                file_ranges.append((adts.track_to_file(x, cuts), adts.track_to_file(y, cuts)))
            cuts = adts.add_cut(cuts, start, end)
        path = audio.path(client_id, track["name"])
        if file_ranges and path.exists():
            try:
                left = adts.cut(path, file_ranges)
                if left.frames == 0:
                    path.unlink(missing_ok=True)
            except adts.AdtsError:
                # A file we cannot cut precisely is removed whole. Losing sound
                # is the safe direction here.
                path.unlink(missing_ok=True)
        t.execute("UPDATE tracks SET cuts = ? WHERE client_id = ? AND name = ?",
                  (json.dumps(cuts), client_id, track["name"]))

    for a, b in touching:
        _drop_lines(t, client_id, "AND end_ms > ? AND start_ms < ?",
                    (a - rec["started_ms"], b - rec["started_ms"]))

    # The summary and the facts were written from lines that may now be gone,
    # so they are thrown away and made again from what is left.
    t.execute("DELETE FROM points WHERE client_id = ?", (client_id,))
    drop_memory_of(t, client_id)
    # A voice sample this recording gave may have come from the stretch that
    # is now gone, so its samples go, and what a remembered voice found in it
    # is worked out again from what is left.
    voices.drop_found(t, client_id)
    status = rec["status"]
    if status in ("done", "failed"):
        status = "queued"
    t.execute(
        "UPDATE recordings SET generation = generation + 1, title = NULL, error = NULL, "
        "need_points = 1, need_memory = (mode = 'work'), need_voices = (mode = 'work' AND hold IS NULL), "
        "status = ?, attempts = 0, next_attempt_ms = NULL WHERE client_id = ?", (status, client_id))
    return "cut"


def all_windows(t: Tx) -> list[tuple[int, int]]:
    return [(r["from_ms"], r["to_ms"]) for r in t.all("SELECT from_ms, to_ms FROM forget_windows")]


def forget(t: Tx, audio: AudioStore, from_ms: int, to_ms: int) -> tuple[int, list[str]]:
    """Forgets one stretch of time everywhere. The stretch is remembered, so a
    recording that arrives later and covers it is cut on arrival.
    Returns how many recordings changed, and the ids that were deleted."""
    t.execute("INSERT INTO forget_windows(from_ms, to_ms, created_ms) VALUES(?, ?, ?)", (from_ms, to_ms, now_ms()))
    changed, deleted = 0, []
    rows = t.all("SELECT client_id FROM recordings WHERE ended_ms > ? AND started_ms < ?", (from_ms, to_ms))
    for row in rows:
        result = apply_windows(t, audio, row["client_id"], [(from_ms, to_ms)])
        if result != "untouched":
            changed += 1
        if result == "deleted":
            deleted.append(row["client_id"])
    return changed, deleted


def expire_audio(t: Tx, audio: AudioStore, days: int, now: int | None = None) -> int:
    """Removes the sound of recordings older than `days`, unless kept. The
    lines and points stay. A recording that is held and was never processed
    loses its sound on the same day: waiting for an answer keeps nothing longer."""
    now = now_ms() if now is None else now
    limit = now - days * 24 * 3600 * 1000
    rows = t.all(
        "SELECT client_id FROM recordings WHERE keep_audio = 0 AND audio_deleted_ms IS NULL "
        "AND (status IN ('done', 'failed') OR (hold IS NOT NULL AND status != 'receiving')) "
        "AND COALESCE(completed_ms, created_ms) < ?", (limit,))
    for row in rows:
        audio.remove_recording(row["client_id"])
        t.execute("UPDATE recordings SET audio_deleted_ms = ? WHERE client_id = ?", (now, row["client_id"]))
    # An upload that never finished: the part that did arrive is not kept
    # either. The app still holds the recording and can send it all again.
    stale = t.all("SELECT client_id FROM recordings WHERE status = 'receiving' AND created_ms < ? "
                  "AND EXISTS (SELECT 1 FROM tracks k WHERE k.client_id = recordings.client_id AND k.received = 1)",
                  (limit,))
    for row in stale:
        audio.remove_recording(row["client_id"])
        t.execute("UPDATE tracks SET received = 0, cuts = '[]' WHERE client_id = ?", (row["client_id"],))
    return len(rows) + len(stale)


def after_purge(db: Database, backups) -> None:
    """Call after committing anything that was removed for privacy. The
    database file is rewritten so freed pages hold no old text, and the backups
    are replaced by one fresh copy, because an older backup still holds what
    was just removed."""
    db.scrub()
    if backups is not None:
        backups.replace_all()
