# SPDX-License-Identifier: LicenseRef-Akroa
"""Companies: the owner's own list, and which company a point is about.

Three rules hold here whatever a model answers:

1. A company exists only because the owner typed it. A model can name one,
   and the name is looked up in the owner's list by its exact name or one of
   its other names. Anything else is no company.
2. What the owner said about a point is never overwritten. The correction is
   kept on the lines the point came from, so it is still there after the
   points are made again.
3. Only a Work recording that is not held carries tags. Turning it Private
   removes them.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field

from .db import Tx
from .errors import ApiError
from .text import fold, now_ms

MAX_NAME = 60
MAX_ALIASES = 12
MAX_NOTE = 600
MAX_MEANING = 300
# How much of the owner's notes one question to the model may carry.
CONTEXT_WORDS = 60
CONTEXT_PEOPLE = 30

_BAD = set("<>{}[]|\\")


def key(value: str) -> str:
    return fold(" ".join(value.split()))


def clean_name(value: object) -> str | None:
    """A company's name or one of its other names: one short line."""
    if not isinstance(value, str):
        return None
    name = " ".join(value.split())
    if not (2 <= len(name) <= MAX_NAME) or any(ch in _BAD for ch in name):
        return None
    return name


def clean_note(value: object, limit: int = MAX_NOTE) -> str | None:
    """A note is kept as typed: only the ends are trimmed and line ends made
    the same. None when it is not text or too long."""
    if not isinstance(value, str):
        return None
    note = value.replace("\r\n", "\n").replace("\r", "\n").strip()
    return note if len(note) <= limit else None


def parse_aliases(value: object) -> list[str] | None:
    """Other names, as a list or as one line with commas. None when one of
    them cannot be a name."""
    if value is None or value == "":
        return []
    if isinstance(value, str):
        value = re.split(r"[,،\n]", value)
    if not isinstance(value, list):
        return None
    out, seen = [], set()
    for raw in value:
        if isinstance(raw, str) and not raw.strip():
            continue
        alias = clean_name(raw)
        if alias is None:
            return None
        if key(alias) not in seen:
            seen.add(key(alias))
            out.append(alias)
    return out if len(out) <= MAX_ALIASES else None


def taken() -> ApiError:
    return ApiError(409, "taken", "Another company already goes by that name")


def _free(t: Tx, keys: list[str], company_id: int | None) -> bool:
    for k in keys:
        row = t.one("SELECT id FROM companies WHERE name_key = ?", (k,))
        if row and row["id"] != company_id:
            return False
        row = t.one("SELECT company_id FROM company_aliases WHERE alias_key = ?", (k,))
        if row and row["company_id"] != company_id:
            return False
    return True


def _set_aliases(t: Tx, company_id: int, name: str, aliases: list[str]) -> None:
    t.execute("DELETE FROM company_aliases WHERE company_id = ?", (company_id,))
    for alias in aliases:
        if key(alias) != key(name):
            t.execute("INSERT INTO company_aliases(company_id, alias, alias_key) VALUES(?, ?, ?)",
                      (company_id, alias, key(alias)))


def add(t: Tx, name: str, aliases: list[str], note: str) -> int:
    if not _free(t, [key(name)] + [key(a) for a in aliases], None):
        raise taken()
    now = now_ms()
    cur = t.execute("INSERT INTO companies(name, name_key, note, created_ms, updated_ms) VALUES(?, ?, ?, ?, ?)",
                    (name, key(name), note, now, now))
    _set_aliases(t, cur.lastrowid, name, aliases)
    return cur.lastrowid


def update(t: Tx, company_id: int, name: str, aliases: list[str], note: str) -> bool:
    if t.one("SELECT 1 FROM companies WHERE id = ?", (company_id,)) is None:
        return False
    if not _free(t, [key(name)] + [key(a) for a in aliases], company_id):
        raise taken()
    t.execute("UPDATE companies SET name = ?, name_key = ?, note = ?, updated_ms = ? WHERE id = ?",
              (name, key(name), note, now_ms(), company_id))
    _set_aliases(t, company_id, name, aliases)
    return True


def remove(t: Tx, company_id: int, words: str = "keep") -> bool:
    """Removes a company and every tag that names it. Its words either stay,
    for all companies, or go with it. Recordings are never touched."""
    if t.one("SELECT 1 FROM companies WHERE id = ?", (company_id,)) is None:
        return False
    if words == "remove":
        t.execute("DELETE FROM words WHERE company_id = ?", (company_id,))
    else:
        t.execute("UPDATE words SET company_id = NULL WHERE company_id = ?", (company_id,))
    t.execute("UPDATE points SET company_id = NULL, company_manual = 0 WHERE company_id = ?", (company_id,))
    t.execute("UPDATE facts SET company_id = NULL WHERE company_id = ?", (company_id,))
    t.execute("UPDATE recordings SET company_id = NULL, company_manual = 0 WHERE company_id = ?", (company_id,))
    t.execute("DELETE FROM line_companies WHERE company_id = ?", (company_id,))
    t.execute("DELETE FROM companies WHERE id = ?", (company_id,))
    return True


def aliases_of(t: Tx, company_id: int) -> list[str]:
    return [r["alias"] for r in t.all("SELECT alias FROM company_aliases WHERE company_id = ? ORDER BY rowid", (company_id,))]


# A recording counts for a company when one of its points is tagged with it,
# or when its owner gave the whole recording to it. Only Work recordings that
# are not held are counted, here and in every filter.
TAGGED = ("r.mode = 'work' AND r.hold IS NULL AND (r.company_id = {c} OR EXISTS "
          "(SELECT 1 FROM points pt WHERE pt.client_id = r.client_id AND pt.company_id = {c}))")


def listing(t: Tx, where: str = "") -> list[dict]:
    """Every company, by name, with its other names and what belongs to it.
    `where` narrows which recordings are counted: the MCP counts only the
    ones it may see."""
    out = []
    for c in t.all("SELECT * FROM companies ORDER BY name COLLATE NOCASE"):
        out.append({
            "id": c["id"], "name": c["name"], "aliases": aliases_of(t, c["id"]), "note": c["note"],
            "recordings": t.value(f"SELECT COUNT(*) FROM recordings r WHERE {TAGGED.format(c='?')}{where}", (c["id"], c["id"])),
            "words": t.value("SELECT COUNT(*) FROM words WHERE company_id = ? AND status = 'active'", (c["id"],)),
        })
    return out


def resolve(t: Tx, value: object) -> int | None:
    """The company a name stands for: its exact name or one of its other
    names, however the letters were cased or marked. Anything else is None."""
    if not isinstance(value, str) or not value.strip() or len(value) > 200:
        return None
    k = key(value)
    row = t.one("SELECT id FROM companies WHERE name_key = ?", (k,))
    if row:
        return row["id"]
    row = t.one("SELECT company_id FROM company_aliases WHERE alias_key = ?", (k,))
    return row["company_id"] if row else None


def given(t: Tx, value: object) -> int | None:
    """A company id sent by a page or an app: null, or the id of a company
    that exists. Raises 400 for anything else."""
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, int) or t.one("SELECT 1 FROM companies WHERE id = ?", (value,)) is None:
        raise ApiError(400, "bad_request", "company_id must be the id of a company, or null")
    return value


def names(t: Tx) -> dict[int, str]:
    return {r["id"]: r["name"] for r in t.all("SELECT id, name FROM companies")}


# --- tags on one recording ---------------------------------------------------

def may_tag(row) -> bool:
    return row["mode"] == "work" and row["hold"] is None


def not_work() -> ApiError:
    return ApiError(409, "not_work", "A Private recording, or one that waits for your answer, cannot belong to a company")


def of_recording(t: Tx, row) -> list[dict]:
    """The companies a recording covers, in the order its points name them."""
    if not may_tag(row):
        return []
    known, out, seen = names(t), [], set()
    ids = [r["company_id"] for r in t.all(
        "SELECT company_id FROM points WHERE client_id = ? AND company_id IS NOT NULL ORDER BY idx", (row["client_id"],))]
    if row["company_id"] is not None:
        ids.append(row["company_id"])
    for cid in ids:
        if cid not in seen and cid in known:
            seen.add(cid)
            out.append({"id": cid, "name": known[cid]})
    return out


def marks(t: Tx, client_id: str) -> dict[int, int | None]:
    return {r["segment_id"]: r["company_id"] for r in t.all(
        "SELECT segment_id, company_id FROM line_companies WHERE client_id = ?", (client_id,))}


def for_point(rec, marked: dict[int, int | None], segment_ids: list[int], proposed: int | None) -> tuple[int | None, int]:
    """Which company a point gets, and whether the owner said so. A line the
    owner corrected decides first, then what the owner said for the whole
    recording, then what the model proposed."""
    for sid in segment_ids:
        if sid in marked:
            return marked[sid], 1
    if rec["company_manual"]:
        return rec["company_id"], 1
    return proposed, 0


def retag_facts(t: Tx, client_id: str) -> None:
    """A fact follows the point that was made from its line. A fact whose line
    no point names keeps what it has."""
    rec = t.one("SELECT company_id, company_manual FROM recordings WHERE client_id = ?", (client_id,))
    if rec is None:
        return
    marked = marks(t, client_id)
    by_line: dict[int, tuple[int | None, int]] = {}
    for p in t.all("SELECT lines, company_id, company_manual FROM points WHERE client_id = ? ORDER BY idx", (client_id,)):
        for sid in json.loads(p["lines"]):
            by_line.setdefault(sid, (p["company_id"], p["company_manual"]))
    for f in t.all("SELECT id, segment_id FROM facts WHERE client_id = ?", (client_id,)):
        sid = f["segment_id"]
        if sid in marked:
            company = marked[sid]
        elif rec["company_manual"]:
            company = rec["company_id"]
        elif sid in by_line and (by_line[sid][0] is not None or by_line[sid][1]):
            company = by_line[sid][0]
        else:
            continue
        t.execute("UPDATE facts SET company_id = ? WHERE id = ?", (company, f["id"]))


def set_recording(t: Tx, client_id: str, company_id: int | None) -> None:
    """The owner gives the whole recording to one company, or to none. Every
    point and fact follows, and earlier corrections of single points go: this
    is the newer word."""
    t.execute("DELETE FROM line_companies WHERE client_id = ?", (client_id,))
    t.execute("UPDATE recordings SET company_id = ?, company_manual = 1 WHERE client_id = ?", (company_id, client_id))
    t.execute("UPDATE points SET company_id = ?, company_manual = 1 WHERE client_id = ?", (company_id, client_id))
    t.execute("UPDATE facts SET company_id = ? WHERE client_id = ?", (company_id, client_id))


def set_point(t: Tx, point, company_id: int | None) -> None:
    """The owner corrects one point. The correction is kept on its lines."""
    for sid in json.loads(point["lines"]):
        t.execute("INSERT INTO line_companies(segment_id, client_id, company_id) VALUES(?, ?, ?) "
                  "ON CONFLICT(segment_id) DO UPDATE SET company_id = excluded.company_id",
                  (sid, point["client_id"], company_id))
    t.execute("UPDATE points SET company_id = ?, company_manual = 1 WHERE id = ?", (company_id, point["id"]))
    retag_facts(t, point["client_id"])


def drop_tags(t: Tx, client_id: str) -> None:
    """A recording that is no longer Work, or is held, belongs to no company."""
    t.execute("DELETE FROM line_companies WHERE client_id = ?", (client_id,))
    t.execute("UPDATE recordings SET company_id = NULL, company_manual = 0 WHERE client_id = ?", (client_id,))
    t.execute("UPDATE points SET company_id = NULL, company_manual = 0 WHERE client_id = ?", (client_id,))
    t.execute("UPDATE facts SET company_id = NULL WHERE client_id = ?", (client_id,))


# --- what a model is told ----------------------------------------------------

def _said(term: str, folded: str) -> bool:
    return re.search(r"(?<!\w)" + re.escape(key(term)) + r"(?!\w)", folded) is not None


def recognised(t: Tx, client_id: str, folded: str) -> set[int]:
    """Companies this recording is known to be about before any model is
    asked: one of the company's names or its own words was said, or the owner
    tagged the recording or one of its lines with it."""
    found = set()
    rec = t.one("SELECT company_id FROM recordings WHERE client_id = ?", (client_id,))
    if rec and rec["company_id"] is not None:
        found.add(rec["company_id"])
    found.update(c for c in marks(t, client_id).values() if c is not None)
    for c in t.all("SELECT id, name FROM companies"):
        if c["id"] in found:
            continue
        terms = [c["name"]] + aliases_of(t, c["id"]) + [
            r["word"] for r in t.all("SELECT word FROM words WHERE company_id = ? AND status = 'active'", (c["id"],))]
        if any(_said(term, folded) for term in terms):
            found.add(c["id"])
    return found


@dataclass
class Context:
    """What the owner taught, cut down to what one recording may be told."""
    terms: list[str] = field(default_factory=list)          # for spelling only
    companies: list[dict] = field(default_factory=list)     # name, aliases, note
    words: list[dict] = field(default_factory=list)         # word, meaning, company
    people: list[dict] = field(default_factory=list)        # name, role, note

    @property
    def tagging(self) -> bool:
        return bool(self.companies)


def _line(text: str, limit: int) -> str:
    """One line of the owner's note, as a model is shown it. It can never
    close a marker or start a new entry."""
    return " ".join(text.split())[:limit].replace("<", "‹")


def context_for(t: Tx, client_id: str, lines) -> Context:
    """The context for writing the points of one Work recording.

    The list of companies is always there, because the model has to choose
    from it. Words that belong to a company, and what they mean, are given
    only when that company is known to be part of this recording. A person's
    note is given only when the person was named in it. No fact is ever part
    of a context, so nothing kept from one company can reach another."""
    folded = fold(" ".join(ln.text for ln in lines))
    inside = recognised(t, client_id, folded)
    known = names(t)
    ctx = Context()
    for c in t.all("SELECT id, name, note FROM companies ORDER BY name COLLATE NOCASE"):
        ctx.companies.append({"name": c["name"], "aliases": aliases_of(t, c["id"]), "note": c["note"]})
    people = t.all("SELECT name, role, note FROM people WHERE status = 'approved' ORDER BY id")
    ctx.terms = [p["name"] for p in people]
    for w in t.all("SELECT word, meaning, company_id FROM words WHERE status = 'active' ORDER BY id"):
        if w["company_id"] is not None and w["company_id"] not in inside:
            continue
        ctx.terms.append(w["word"])
        if w["meaning"] and len(ctx.words) < CONTEXT_WORDS:
            ctx.words.append({"word": w["word"], "meaning": w["meaning"], "company": known.get(w["company_id"])})
    for c in ctx.companies:
        ctx.terms += [c["name"]] + c["aliases"]
    for p in people:
        if p["note"] and len(ctx.people) < CONTEXT_PEOPLE and _said(p["name"], folded):
            ctx.people.append({"name": p["name"], "role": p["role"], "note": p["note"]})
    return ctx


def render(ctx: Context, notes: bool = True) -> str:
    """The owner's list as a model is shown it. With `notes` False only the
    names are given: that is what the memory question gets, so nothing the
    owner typed can come back as a fact."""
    if not ctx.companies:
        return ""
    out = ['\nThe owner\'s own list of companies. A "company" may only be one of these names, written exactly, or null:']
    for c in ctx.companies:
        row = "- " + _line(c["name"], MAX_NAME)
        if c["aliases"]:
            row += " (also called: " + ", ".join(_line(a, MAX_NAME) for a in c["aliases"]) + ")"
        if notes and c["note"]:
            row += ": " + _line(c["note"], 300)
        out.append(row)
    if notes and ctx.words:
        out.append("What some words mean, in the owner's words:")
        for w in ctx.words:
            where = f" [{_line(w['company'], MAX_NAME)}]" if w["company"] else ""
            out.append(f"- {_line(w['word'], 40)}{where}: {_line(w['meaning'], 200)}")
    if notes and ctx.people:
        out.append("People who were named, in the owner's words:")
        for p in ctx.people:
            role = f" ({_line(p['role'], 60)})" if p["role"] else ""
            out.append(f"- {_line(p['name'], 60)}{role}: {_line(p['note'], 200)}")
    if notes:
        out.append("These notes help you understand the talk. They were not said in it, so no point may be made from them.")
    return "\n".join(out)


# --- what was taught since the points were made -------------------------------

def taught_since(t: Tx, row) -> list[str]:
    """Names and words the owner taught or changed after this recording's
    points were made, and that were said in it. The page then offers to make
    the points again. Nothing is changed here."""
    if row["mode"] != "work" or row["status"] != "done" or row["processed_ms"] is None:
        return []
    since = row["processed_ms"]
    terms: list[tuple[str, list[str]]] = []
    for w in t.all("SELECT word FROM words WHERE status = 'active' AND updated_ms > ? "
                   "AND (meaning != '' OR company_id IS NOT NULL) ORDER BY id", (since,)):
        terms.append((w["word"], [w["word"]]))
    for c in t.all("SELECT id, name FROM companies WHERE updated_ms > ? ORDER BY id", (since,)):
        terms.append((c["name"], [c["name"]] + aliases_of(t, c["id"])))
    for p in t.all("SELECT name FROM people WHERE status = 'approved' AND note != '' AND updated_ms > ? ORDER BY id", (since,)):
        terms.append((p["name"], [p["name"]]))
    if not terms:
        return []
    folded = fold(" ".join(r["text"] for r in t.all(
        "SELECT text FROM segments WHERE client_id = ? AND failed = 0 AND hidden = 0 ORDER BY idx", (row["client_id"],))))
    return [label for label, forms in terms if any(_said(form, folded) for form in forms)][:8]
