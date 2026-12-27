# SPDX-License-Identifier: LicenseRef-Akroa
"""Parts of a recording its owner cut out.

A cut hides a stretch of time. The lines said in it leave the transcript,
the points, the notes, memory, search and the MCP, and nothing else happens:
the sound stays whole and a cut can be taken back at any time. (That is the
difference to "forget", which removes sound for good and is kept in
`tracks.cuts`. Hence the other name here.)

A line is hidden when its middle lies inside a cut. Hidden lines keep their
number, so every other line and every point keeps the numbers it had.

Points that came from a hidden line are removed at once. The other points
stay as they are, still true, and the page offers to make them again. No
model runs because of a cut.
"""
from __future__ import annotations

import json

from .db import Tx
from .errors import ApiError, bad_request, not_found
from .text import now_ms

MAX_CUTS = 200


def listing(t: Tx, client_id: str) -> list[dict]:
    """The cuts of one recording in order, with how many lines each hides."""
    cuts = t.all("SELECT id, start_ms, end_ms FROM hides WHERE client_id = ? ORDER BY start_ms", (client_id,))
    middles = [(r["start_ms"] + r["end_ms"]) // 2 for r in
               t.all("SELECT start_ms, end_ms FROM segments WHERE client_id = ? AND hidden = 1", (client_id,))]
    return [{"id": c["id"], "start_ms": c["start_ms"], "end_ms": c["end_ms"],
             "lines": sum(c["start_ms"] <= m < c["end_ms"] for m in middles)} for c in cuts]


def mark(t: Tx, client_id: str) -> int:
    """Sets which lines are hidden, from the cuts as they stand. Called after
    a cut changes and after the lines were made again. Returns how many
    lines changed."""
    cuts = [(r["start_ms"], r["end_ms"]) for r in t.all("SELECT start_ms, end_ms FROM hides WHERE client_id = ?", (client_id,))]
    changed = 0
    for s in t.all("SELECT id, start_ms, end_ms, hidden FROM segments WHERE client_id = ?", (client_id,)):
        middle = (s["start_ms"] + s["end_ms"]) // 2
        hidden = int(any(a <= middle < b for a, b in cuts))
        if hidden != s["hidden"]:
            t.execute("UPDATE segments SET hidden = ? WHERE id = ?", (hidden, s["id"]))
            changed += 1
    return changed


def _settle(t: Tx, client_id: str) -> None:
    """After the cuts changed: the lines, and the points that came from them."""
    if mark(t, client_id) == 0:
        return
    hidden = {r["id"] for r in t.all("SELECT id FROM segments WHERE client_id = ? AND hidden = 1", (client_id,))}
    for p in t.all("SELECT id, lines FROM points WHERE client_id = ?", (client_id,)):
        if hidden.intersection(json.loads(p["lines"])):
            t.execute("DELETE FROM points WHERE id = ?", (p["id"],))
    # The points left are true, and they were written with the cut part in
    # view. The page says so and offers to make them again.
    t.execute("UPDATE recordings SET points_stale = 1 WHERE client_id = ? AND processed_ms IS NOT NULL", (client_id,))
    from . import pointnames        # here, not at the top: it reads voices, which reads this module
    pointnames.follow(t, client_id)     # a voice heard only in the cut part takes its number with it


def _recording(t: Tx, client_id: str):
    row = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
    if row is None:
        raise not_found()
    if row["status"] not in ("done", "failed"):
        raise ApiError(409, "busy", "This recording is still being worked on")
    return row


def _span(t: Tx, row, body) -> tuple[int, int]:
    """The stretch a request names: milliseconds from the start, or a first
    and a last line."""
    if not isinstance(body, dict):
        raise bad_request("The body must be a JSON object")
    length = max(0, row["ended_ms"] - row["started_ms"])
    if "from_line" in body or "to_line" in body:
        first, last = body.get("from_line"), body.get("to_line", body.get("from_line"))
        if not all(isinstance(n, int) and not isinstance(n, bool) and n >= 1 for n in (first, last)) or last < first:
            raise bad_request("from_line and to_line must be line numbers, the first not after the last")
        got = t.one("SELECT MIN(start_ms) AS a, MAX(end_ms) AS b, COUNT(*) AS n FROM segments "
                    "WHERE client_id = ? AND idx BETWEEN ? AND ?", (row["client_id"], first - 1, last - 1))
        if not got["n"]:
            raise bad_request("No such lines")
        return got["a"], got["b"]
    start, end = body.get("start_ms"), body.get("end_ms")
    if not all(isinstance(n, int) and not isinstance(n, bool) for n in (start, end)):
        raise bad_request("start_ms and end_ms must be whole numbers, or give from_line and to_line")
    start, end = max(0, start), min(end, max(length, 1))
    if end - start < 200:
        raise bad_request("A cut must be at least a fifth of a second long and lie inside the recording")
    return start, end


def add(t: Tx, client_id: str, body) -> None:
    """Cuts a stretch. A cut that touches earlier ones becomes one with them."""
    row = _recording(t, client_id)
    start, end = _span(t, row, body)
    for old in t.all("SELECT id, start_ms, end_ms FROM hides WHERE client_id = ? AND start_ms <= ? AND end_ms >= ?",
                     (client_id, end, start)):
        start, end = min(start, old["start_ms"]), max(end, old["end_ms"])
        t.execute("DELETE FROM hides WHERE id = ?", (old["id"],))
    if t.value("SELECT COUNT(*) FROM hides WHERE client_id = ?", (client_id,)) >= MAX_CUTS:
        raise ApiError(409, "too_many_cuts", f"A recording takes at most {MAX_CUTS} cuts")
    t.execute("INSERT INTO hides(client_id, start_ms, end_ms, created_ms) VALUES(?,?,?,?)", (client_id, start, end, now_ms()))
    _settle(t, client_id)


def remove(t: Tx, client_id: str, cut_id: int) -> None:
    """Takes a cut back. Its lines are in the transcript again."""
    _recording(t, client_id)
    if t.execute("DELETE FROM hides WHERE id = ? AND client_id = ?", (cut_id, client_id)).rowcount == 0:
        raise not_found("No such cut")
    _settle(t, client_id)
