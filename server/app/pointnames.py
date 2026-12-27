# SPDX-License-Identifier: LicenseRef-Akroa
"""The points keep up with the names of the voices.

The points model is shown "Speaker 1", "Speaker 2" for voices nobody has
named yet, and it writes those into the points and the title. When a voice is
named afterwards, or a number moves because another voice turned out to be
the owner, the points would go on calling people by names the transcript no
longer shows.

So the names the points were written with are kept beside the recording
(`recordings.point_names`, voice label to name). Whenever names may have
changed, `follow` compares that with the names of now and replaces what
differs, in the points, the facts and the title, all in one pass so that two names
can swap. No model is asked.
"""
from __future__ import annotations

import json
import re

from . import voices
from .db import Tx

# A name the points cannot be searched for: every sentence may hold it.
_UNFINDABLE = {"me", "speaker", "i", ""}


def now(t: Tx, client_id: str) -> dict[str, str]:
    """Voice label to the name a text about this recording should use now.
    The owner is written by name where one is known."""
    rows = voices.listing(t, client_id)
    owner = t.one("SELECT name FROM people WHERE is_me = 1 AND status = 'approved'") if any(r["me"] for r in rows) else None
    return {r["label"]: (owner["name"] if r["me"] and owner is not None else r["name"]) for r in rows}


def follow(t: Tx, client_id: str) -> int:
    """Brings the points and the title of one recording up to the names of
    now. Returns how many texts changed."""
    rec = t.one("SELECT title, point_names FROM recordings WHERE client_id = ?", (client_id,))
    if rec is None or not rec["point_names"]:
        return 0        # points made before names were kept, or none yet
    try:
        written = json.loads(rec["point_names"])
    except ValueError:
        return 0
    if not isinstance(written, dict):
        return 0
    current = now(t, client_id)
    # A label that is gone keeps its old name: two voices were joined, or the
    # lines were made again and the points will be too.
    current = {label: current.get(label, name) for label, name in written.items()} | {
        label: name for label, name in current.items() if label not in written}
    if current == written:
        return 0

    used = [name for name in written.values() if isinstance(name, str)]
    swap = {}
    for label, old in written.items():
        new = current[label]
        if not isinstance(old, str) or old == new or old.strip().lower() in _UNFINDABLE:
            continue
        if used.count(old) > 1:
            continue    # two voices under one name: which one a sentence means cannot be told
        swap[old] = new
    changed = 0
    if swap:
        # Longest first, and never inside a longer word or number: "Speaker 1" is not in "Speaker 12".
        pattern = re.compile("|".join(r"(?<!\w)" + re.escape(old) + r"(?!\w)" for old in sorted(swap, key=len, reverse=True)))
        put = lambda text: pattern.sub(lambda m: swap[m.group()], text)     # noqa: E731
        for row in t.all("SELECT id, text FROM points WHERE client_id = ?", (client_id,)):
            text = put(row["text"])
            if text != row["text"]:
                t.execute("UPDATE points SET text = ? WHERE id = ?", (text, row["id"]))
                changed += 1
        # The memory was written from the same lines under the same names.
        for row in t.all("SELECT id, text FROM facts WHERE client_id = ?", (client_id,)):
            text = put(row["text"])
            if text != row["text"]:
                t.execute("UPDATE facts SET text = ? WHERE id = ?", (text, row["id"]))
                changed += 1
        if rec["title"]:
            title = put(rec["title"])
            if title != rec["title"]:
                t.execute("UPDATE recordings SET title = ? WHERE client_id = ?", (title, client_id))
                changed += 1
    t.execute("UPDATE recordings SET point_names = ? WHERE client_id = ?",
              (json.dumps(current, ensure_ascii=False), client_id))
    return changed


def follow_all(t: Tx) -> None:
    """After a change to a person, who may be heard in many recordings."""
    for row in t.all("SELECT client_id FROM recordings WHERE point_names IS NOT NULL"):
        follow(t, row["client_id"])
