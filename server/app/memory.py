# SPDX-License-Identifier: LicenseRef-Akroa
"""Memory: people, facts and words. Who gets in is decided in privacy.py.
This file stores what was let in, and carries out the owner's yes and no."""
from __future__ import annotations

import re

from . import companies, privacy, voices
from .db import Tx
from .points import MemoryResult
from .text import fold, now_ms
from .text import words as split_words

_STATUS = {"keep": "kept", "hold": "held", "review": "review"}


def prune_people(t: Tx) -> None:
    """A proposed person with no fact left is not a proposal any more.
    A person a recording introduced, with no Work recording left behind
    them, goes too."""
    t.execute(
        "DELETE FROM people WHERE origin = 'recording' AND status = 'proposed' "
        "AND NOT EXISTS (SELECT 1 FROM facts f WHERE f.person_id = people.id)")
    t.execute(
        "DELETE FROM people WHERE origin = 'recording' "
        "AND NOT EXISTS (SELECT 1 FROM person_evidence e WHERE e.person_id = people.id)")


def store_candidates(t: Tx, client_id: str, result: MemoryResult, line_to_segment: dict[int, int]) -> dict:
    """Runs every proposal from the model through the rules and stores what
    passes. Called inside the transaction that has just re-checked the
    recording is still a Work recording. Returns counts, for the log."""
    mode = t.value("SELECT mode FROM recordings WHERE client_id = ?", (client_id,))
    counts = {"kept": 0, "held": 0, "review": 0, "dropped": 0, "people": 0, "words": 0}
    valid = set(line_to_segment)
    new_people = 0
    seen = set()

    # Every name this answer mentions anywhere. A fact that leaves its person
    # out but has one of these names in its text is treated as being about
    # that person, so it cannot slip past the yes it needs.
    mentioned = []
    for raw in list(result.facts[: privacy.MAX_FACTS_PER_RECORDING * 3]) + list(result.people[:50]):
        if isinstance(raw, dict):
            name = privacy.clean_name(raw.get("person") if "person" in raw else raw.get("name"))
            if name and fold(name) not in {fold(m) for m in mentioned}:
                mentioned.append(name)
    waiting = [r["name"] for r in t.all("SELECT name FROM people WHERE status = 'proposed'")]
    watch = [(n, re.compile(r"(?<!\w)" + re.escape(fold(n)) + r"(?!\w)")) for n in mentioned + waiting]

    for raw in result.facts[: privacy.MAX_FACTS_PER_RECORDING * 3]:
        if not isinstance(raw, dict):
            counts["dropped"] += 1
            continue
        if counts["kept"] + counts["held"] + counts["review"] >= privacy.MAX_FACTS_PER_RECORDING:
            counts["dropped"] += 1
            continue
        given = raw.get("person")
        name = privacy.clean_name(given)
        if name is None and given not in (None, ""):
            # It named someone, but not in a form that can be a name. The fact
            # is not kept as if it were about nobody.
            counts["dropped"] += 1
            continue
        if name is None and isinstance(raw.get("text"), str):
            folded = fold(raw["text"])
            name = next((n for n, pattern in watch if pattern.search(folded)), None)
        person = t.one("SELECT id, status FROM people WHERE name_key = ?", (fold(name),)) if name else None
        approved = None if name is None else bool(person and person["status"] == "approved")
        candidate = privacy.Candidate(kind=raw.get("kind"), text=raw.get("text"), line=raw.get("line"),
                                      person=name, sensitive=raw.get("sensitive"))
        verdict = privacy.judge_fact(candidate, mode=mode, valid_lines=valid, person_approved=approved)
        if not verdict.stored:
            counts["dropped"] += 1
            continue
        text = " ".join(candidate.text.split())
        key = (candidate.kind.strip().lower(), fold(text))
        if key in seen:
            continue
        seen.add(key)

        person_id = None
        if name:
            if person is None:
                # Not too many new people from one recording. Past the limit
                # the fact is dropped instead of quietly losing its person.
                if new_people >= privacy.MAX_PEOPLE_PER_RECORDING:
                    counts["dropped"] += 1
                    continue
                cur = t.execute(
                    "INSERT INTO people(name, name_key, status, origin, created_ms) VALUES(?, ?, 'proposed', 'recording', ?)",
                    (name, fold(name), now_ms()))
                person_id = cur.lastrowid
                new_people += 1
                counts["people"] += 1
            else:
                person_id = person["id"]
            t.execute("INSERT OR IGNORE INTO person_evidence(person_id, client_id) VALUES(?, ?)", (person_id, client_id))

        status = _STATUS[verdict.action]
        # The company is looked up in the owner's list: an exact name, or none.
        t.execute(
            "INSERT INTO facts(client_id, segment_id, kind, text, person_id, status, reason, created_ms, company_id) "
            "VALUES(?,?,?,?,?,?,?,?,?)",
            (client_id, line_to_segment[candidate.line], key[0], text, person_id, status, verdict.reason or None, now_ms(),
             companies.resolve(t, raw.get("company"))))
        counts[status] += 1

    # A role is taken only for a person who came in with a fact, and only when
    # the role itself says nothing sensitive.
    for raw in result.people[:50]:
        if not isinstance(raw, dict):
            continue
        name, role = privacy.clean_name(raw.get("name")), raw.get("role")
        if not name or not isinstance(role, str):
            continue
        role = " ".join(role.split())[:60]
        if not role or privacy.sensitive_topics(role):
            continue
        t.execute(
            "UPDATE people SET role = ? WHERE name_key = ? AND role IS NULL AND status = 'proposed' "
            "AND EXISTS (SELECT 1 FROM person_evidence e WHERE e.person_id = people.id AND e.client_id = ?)",
            (role, fold(name), client_id))

    for raw in result.words[:100]:
        if counts["words"] >= privacy.MAX_WORDS_PER_RECORDING:
            break
        word = privacy.clean_word(raw)
        if not word:
            continue
        cur = t.execute(
            "INSERT OR IGNORE INTO words(word, word_key, status, origin_client_id, created_ms) VALUES(?, ?, 'proposed', ?, ?)",
            (word, fold(word), client_id, now_ms()))
        counts["words"] += cur.rowcount

    # A fact follows the point made from its line, and the owner's own tags.
    companies.retag_facts(t, client_id)
    prune_people(t)
    return counts


# --- the owner's yes and no --------------------------------------------------

def approve_person(t: Tx, person_id: int) -> bool:
    cur = t.execute("UPDATE people SET status = 'approved' WHERE id = ?", (person_id,))
    # Facts that only waited for this yes are now kept. Facts waiting for
    # their own review still wait.
    t.execute("UPDATE facts SET status = 'kept', reason = NULL WHERE person_id = ? AND status = 'held'", (person_id,))
    return cur.rowcount > 0


def forget_person(t: Tx, person_id: int) -> bool:
    """Removes a person and every fact about them. Used for "no" on a
    proposal and for "forget" on someone approved earlier. Their remembered
    voice goes with them, and no recording points at them any more."""
    from . import pointnames        # here, not at the top: it reads voices, which reads this module
    voices.forget_person(t, person_id)
    cur = t.execute("DELETE FROM people WHERE id = ?", (person_id,))
    pointnames.follow_all(t)        # points that named them go back to "Speaker N"
    return cur.rowcount > 0


def add_person(t: Tx, name: str, role: str | None = None, note: str | None = None) -> int | None:
    clean = privacy.clean_name(name)
    if not clean:
        return None
    row = t.one("SELECT id FROM people WHERE name_key = ?", (fold(clean),))
    if row:
        t.execute("UPDATE people SET status = 'approved', origin = 'manual', role = COALESCE(?, role) WHERE id = ?",
                  (role, row["id"]))
        approve_person(t, row["id"])
        person_id = row["id"]
    else:
        cur = t.execute(
            "INSERT INTO people(name, name_key, role, status, origin, created_ms) VALUES(?, ?, ?, 'approved', 'manual', ?)",
            (clean, fold(clean), role, now_ms()))
        person_id = cur.lastrowid
    if note:
        set_person_note(t, person_id, note)
    return person_id


def set_person_note(t: Tx, person_id: int, note: str) -> bool:
    """What the owner typed about a person. It is kept as typed and is never
    turned into a fact."""
    return t.execute("UPDATE people SET note = ?, updated_ms = ? WHERE id = ?", (note, now_ms(), person_id)).rowcount > 0


def approve_fact(t: Tx, fact_id: int) -> bool:
    """Yes on a fact in review. If its person is not approved yet it goes on
    waiting for them."""
    row = t.one(
        "SELECT f.id, p.status AS person_status FROM facts f LEFT JOIN people p ON p.id = f.person_id "
        "WHERE f.id = ? AND f.status = 'review'", (fact_id,))
    if row is None:
        return False
    status = "held" if row["person_status"] == "proposed" else "kept"
    t.execute("UPDATE facts SET status = ?, reason = NULL WHERE id = ?", (status, fact_id))
    return True


def reject_fact(t: Tx, fact_id: int) -> bool:
    cur = t.execute("DELETE FROM facts WHERE id = ?", (fact_id,))
    prune_people(t)
    return cur.rowcount > 0


_KEEP = object()


def add_word(t: Tx, word: str, meaning=_KEEP, company_id=_KEEP) -> bool:
    """Teaches a word. `meaning` and `company_id` are the owner's own entry:
    left out, a word that is already there keeps what it has."""
    clean = " ".join(word.split())
    if not (2 <= len(clean) <= 40):
        return False
    now = now_ms()
    t.execute(
        "INSERT INTO words(word, word_key, status, origin_client_id, created_ms, updated_ms) VALUES(?, ?, 'active', NULL, ?, ?) "
        "ON CONFLICT(word_key) DO UPDATE SET status = 'active', updated_ms = excluded.updated_ms",
        (clean, fold(clean), now, now))
    if meaning is not _KEEP:
        t.execute("UPDATE words SET meaning = ? WHERE word_key = ?", (meaning, fold(clean)))
    if company_id is not _KEEP:
        t.execute("UPDATE words SET company_id = ? WHERE word_key = ?", (company_id, fold(clean)))
    return True


def set_word(t: Tx, word_id: int, meaning: str, company_id: int | None) -> bool:
    """The owner's meaning for a word, and the one company it belongs to, or
    None for all of them."""
    return t.execute("UPDATE words SET meaning = ?, company_id = ?, updated_ms = ? WHERE id = ?",
                     (meaning, company_id, now_ms(), word_id)).rowcount > 0


def approve_word(t: Tx, word_id: int) -> bool:
    return t.execute("UPDATE words SET status = 'active', updated_ms = ? WHERE id = ?", (now_ms(), word_id)).rowcount > 0


def remove_word(t: Tx, word_id: int) -> bool:
    return t.execute("DELETE FROM words WHERE id = ?", (word_id,)).rowcount > 0


def active_words(t: Tx) -> list[str]:
    return [r["word"] for r in t.all("SELECT word FROM words WHERE status = 'active' ORDER BY id")]


def spelling_terms(t: Tx) -> list[str]:
    """Names and words given to the models so they spell them the same way:
    approved people, taught words, and the owner's companies with the other
    names they go by."""
    names = [r["name"] for r in t.all("SELECT name FROM people WHERE status = 'approved' ORDER BY id")]
    firms = []
    for c in t.all("SELECT id, name FROM companies ORDER BY id"):
        firms += [c["name"]] + companies.aliases_of(t, c["id"])
    return names + active_words(t) + firms


_EDGES = ".,;:!?()[]\"'،؟«»…"


def _worth_teaching(word: str, first: bool) -> bool:
    """A word typed into a fix is worth proposing only if it looks like a name
    or a term. In a script with capitals that means a capital or a digit, and
    the capital that merely starts the sentence does not count. Arabic has no
    capitals, so there the only test is the one the caller makes: that no
    other line has the word."""
    if word.lower() == word.upper():
        return True
    rest = word[1:] if first else word
    return any(c.isupper() or c.isdigit() for c in rest)


def learn_from_fix(t: Tx, client_id: str, before: str, after: str, line_id: int | None = None) -> int:
    """When the owner fixes a line in a Work recording, the names and terms
    they typed that the speech model has never written are proposed as words
    to teach it. They wait for a yes like every proposal. Nothing is learned
    from a Private recording."""
    mode = t.value("SELECT mode FROM recordings WHERE client_id = ?", (client_id,))
    if mode != "work":
        return 0
    old = {fold(w.strip(_EDGES)) for w in before.split()}
    added = 0
    for i, token in enumerate(after.split()):
        word = privacy.clean_word(token.strip(_EDGES))
        if not word or len(word) < 3 or fold(word) in old or not _worth_teaching(word, first=i == 0):
            continue
        # A word some other line already has is one the speech model can spell.
        match = " AND ".join(f'"{part}"' for part in split_words(word))
        if match and t.one("SELECT rowid FROM lines_fts WHERE lines_fts MATCH ? AND rowid IS NOT ? LIMIT 1", (match, line_id)):
            continue
        cur = t.execute(
            "INSERT OR IGNORE INTO words(word, word_key, status, origin_client_id, created_ms) VALUES(?, ?, 'proposed', ?, ?)",
            (word, fold(word), client_id, now_ms()))
        added += cur.rowcount
        if added >= 5:
            break
    return added
