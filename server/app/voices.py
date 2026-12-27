# SPDX-License-Identifier: LicenseRef-Akroa
"""Voices: who is who in a recording.

The rule this file keeps, whatever a model answers:

- A voice is remembered only when the owner names a person and chooses to
  remember their voice. Nobody else gets a profile.
- What is remembered is a short list of numbers per person, never sound. It
  comes from Work recordings only, it stays in this database, and every sample
  can be removed.
- A recording that turns Private, is held, is cut by a forget or is deleted
  takes the samples it gave with it.
- An unknown voice stays "Speaker 1". A weak match is a question to the owner,
  never a name. The MCP and Slack only ever see names.

The numbers that describe a voice live in this file while a recording is being
matched and in `voice_samples` when the owner asked. They are never logged.
"""
from __future__ import annotations

import json
import math
import struct
from dataclasses import dataclass, field

from . import adts
from .db import Tx
from .errors import ApiError, bad_request, not_found
from .speech import SpeechError, Voice
from .text import fold, now_ms

MAX_SAMPLES = 5             # per person and track, the newest win
ALONE_SECONDS = 90.0        # how much of one voice is sent to be measured
MIN_PIECE_MS = 400          # a shorter stretch says too little about a voice
MIN_NAME_SECONDS = 3.0      # below this a voice is asked about at most
MIN_TALK_MS = 1000          # a voice shorter than this is not joined to another
JOIN_COVER = 0.5            # share of the shorter voice that must overlap
JOIN_SLACK_MS = 300
MIXED_BELOW = 4.0           # the two halves of one voice score under this: two people

AGREE = "Only remember a voice when that person agrees."


# --- numbers -----------------------------------------------------------------

def score(a: Voice, b: Voice) -> float:
    """How alike two voices are. The plain likeness is set against how each
    voice scores on a fixed set of public voices, so one threshold holds for a
    quiet room and for a phone line."""
    if len(a.vector) != len(b.vector):
        return -math.inf
    dot = sum(x * y for x, y in zip(a.vector, b.vector))
    return 0.5 * ((dot - a.mean) / a.std + (dot - b.mean) / b.std)


def mixed(voice: Voice, settings) -> bool:
    """True when what was split off as one voice sounds like two people.
    Measured: every merged pair scored under 4.0, and one single voice in 57
    did. Such a voice is never remembered, and never named without asking."""
    return voice.alike is not None and voice.alike < MIXED_BELOW


def pack(vector) -> bytes:
    return struct.pack(f"<{len(vector)}f", *vector)


def unpack(blob: bytes) -> tuple[float, ...]:
    return struct.unpack(f"<{len(blob) // 4}f", blob)


# --- who talks when ----------------------------------------------------------

@dataclass
class Talk:
    label: str
    track: str
    first: int                                  # the line it first speaks on
    spans: list[tuple[int, int]] = field(default_factory=list)   # recording time, ms

    @property
    def total(self) -> int:
        return sum(b - a for a, b in self.spans)


def _merge(spans: list[tuple[int, int]]) -> list[tuple[int, int]]:
    out: list[list[int]] = []
    for a, b in sorted(spans):
        if out and a <= out[-1][1]:
            out[-1][1] = max(out[-1][1], b)
        elif b > a:
            out.append([a, b])
    return [(a, b) for a, b in out]


def _overlap(a: list[tuple[int, int]], b: list[tuple[int, int]]) -> int:
    i = j = total = 0
    while i < len(a) and j < len(b):
        lo, hi = max(a[i][0], b[j][0]), min(a[i][1], b[j][1])
        if hi > lo:
            total += hi - lo
        if a[i][1] < b[j][1]:
            i += 1
        else:
            j += 1
    return total


def _minus(a: list[tuple[int, int]], b: list[tuple[int, int]]) -> list[tuple[int, int]]:
    out = []
    for lo, hi in a:
        at = lo
        for x, y in b:
            if y <= at or x >= hi:
                continue
            if x > at:
                out.append((at, x))
            at = max(at, y)
            if at >= hi:
                break
        if at < hi:
            out.append((at, hi))
    return out


def talks(t: Tx, client_id: str) -> dict[str, Talk]:
    out: dict[str, Talk] = {}
    for row in t.all("SELECT idx, track, speaker, start_ms, end_ms FROM segments WHERE client_id = ? AND hidden = 0 ORDER BY idx", (client_id,)):
        talk = out.setdefault(row["speaker"], Talk(row["speaker"], row["track"], row["idx"]))
        talk.spans.append((row["start_ms"], row["end_ms"]))
    for talk in out.values():
        talk.spans = _merge(talk.spans)
    return out


class _Sets:
    """Which labels are the same person."""

    def __init__(self, labels):
        self.parent = {label: label for label in labels}

    def find(self, label: str) -> str:
        while self.parent[label] != label:
            label = self.parent[label]
        return label

    def join(self, a: str, b: str) -> None:
        self.parent[self.find(b)] = self.find(a)

    def groups(self) -> list[list[str]]:
        out: dict[str, list[str]] = {}
        for label in self.parent:
            out.setdefault(self.find(label), []).append(label)
        return list(out.values())


def join_by_time(talk: dict[str, Talk], sets: _Sets | None = None) -> _Sets:
    """A voice on the microphone and a voice on the other track that talk at
    the same moments are one person heard twice: the laptop's speakers reach
    the microphone, or the far end sends a voice back."""
    sets = sets or _Sets(talk)
    for a in talk.values():
        for b in talk.values():
            # "me" is a whole microphone that was not split by speaker. It
            # holds whatever the room heard, so its timing says nothing.
            if a.track != "mic" or b.track != "app" or a.label == "me" or min(a.total, b.total) < MIN_TALK_MS:
                continue
            wide = _merge([(x - JOIN_SLACK_MS, y + JOIN_SLACK_MS) for x, y in b.spans])
            if _overlap(a.spans, wide) / min(a.total, b.total) >= JOIN_COVER:
                sets.join(a.label, b.label)
    return sets


def _lead(talk: dict[str, Talk], members: list[str]) -> str:
    """The label a joined pair goes by: the one that talks more."""
    return max(members, key=lambda label: (talk[label].total, talk[label].track == "mic", label))


def alone_ranges(talk: dict[str, Talk], label: str, offset_ms: int, cuts) -> list[tuple[float, float]]:
    """The stretches where only this voice talks on its track, longest first,
    up to ALONE_SECONDS, in seconds of the track's file."""
    mine = talk[label]
    others = _merge([s for o in talk.values() if o.label != label and o.track == mine.track for s in o.spans])
    out, left = [], int(ALONE_SECONDS * 1000)
    for a, b in sorted(_minus(mine.spans, others), key=lambda s: s[0] - s[1]):
        start, end = adts.track_to_file(a - offset_ms, cuts), adts.track_to_file(b - offset_ms, cuts)
        end = min(end, start + left)
        if end - start < MIN_PIECE_MS:
            continue
        out.append((start / 1000, end / 1000))
        left -= end - start
        if left < MIN_PIECE_MS:
            break
    return out


# --- what is stored about a voice in one recording ----------------------------

@dataclass
class Mark:
    name: str = ""
    person_id: int | None = None
    match: str | None = None
    score: float | None = None
    same_as: str | None = None
    refused: list[int] = field(default_factory=list)

    @property
    def owners(self) -> bool:
        """The owner typed a name or said who this is."""
        return bool(self.name) or self.match == "owner"

    @property
    def empty(self) -> bool:
        return not (self.name or self.match or self.same_as or self.refused)


def _marks(t: Tx, client_id: str) -> dict[str, Mark]:
    out = {}
    for r in t.all("SELECT * FROM speakers WHERE client_id = ?", (client_id,)):
        try:
            refused = [int(x) for x in json.loads(r["refused"])]
        except (ValueError, TypeError):
            refused = []
        out[r["label"]] = Mark(r["name"], r["person_id"], r["match"], r["score"], r["same_as"], refused)
    return out


def _save(t: Tx, client_id: str, marks: dict[str, Mark]) -> None:
    t.execute("DELETE FROM speakers WHERE client_id = ?", (client_id,))
    for label, m in marks.items():
        if m.empty:
            continue
        t.execute("INSERT INTO speakers(client_id, label, name, person_id, match, score, same_as, refused) "
                  "VALUES(?,?,?,?,?,?,?,?)",
                  (client_id, label, m.name, m.person_id, m.match, m.score, m.same_as, json.dumps(sorted(set(m.refused)))))


def allowed(rec) -> bool:
    """Only a Work recording that nothing holds is matched, or can give a sample."""
    return rec is not None and rec["mode"] == "work" and rec["hold"] is None


def _stored_groups(talk: dict[str, Talk], marks: dict[str, Mark]) -> list[tuple[str, list[str]]]:
    """(lead, members) for every person in a recording, in order of first speaking."""
    lead = {}
    for label in talk:
        other = marks[label].same_as if label in marks else None
        lead[label] = other if other in talk and other != label else label
    groups: dict[str, list[str]] = {}
    for label in sorted(talk, key=lambda x: talk[x].first):
        groups.setdefault(lead[label], []).append(label)
    return list(groups.items())


def listing(t: Tx, client_id: str, rec=None) -> list[dict]:
    """Every person heard in a recording, in order of first speaking: the
    name shown, who it is when known, and a guess when one waits. This is the
    one place a name is decided, for the pages, the apps and the MCP."""
    rec = rec or t.one("SELECT mode, hold, source FROM recordings WHERE client_id = ?", (client_id,))
    talk = talks(t, client_id)
    if rec is None or not talk:
        return []
    marks = _marks(t, client_id)
    groups = _stored_groups(talk, marks)
    open_ = allowed(rec)
    people = {r["id"]: r for r in t.all("SELECT id, name, is_me FROM people WHERE status = 'approved'")} if open_ else {}

    # "Most of the time the microphone is me" is a hint and nothing more. It
    # holds while exactly one person is heard on the microphone alone on a
    # call (someone also heard on the other track is the far end coming out
    # of the speakers) and no voice was remembered for the owner. Once there
    # is one, the microphone is matched like every other voice.
    on_mic = [lead for lead, members in groups if all(talk[m].track == "mic" and m != "me" for m in members)]
    hint = rec["source"] == "call" and len(on_mic) == 1
    if hint and open_:
        hint = t.one("SELECT 1 FROM voice_samples v JOIN people p ON p.id = v.person_id WHERE p.is_me = 1") is None
    remembered = {(r["label"], r["person_id"]) for r in
                  t.all("SELECT label, person_id FROM voice_samples WHERE client_id = ?", (client_id,))} if open_ else set()

    out, n = [], 0
    for lead, members in groups:
        mark = marks.get(lead, Mark())
        typed = next((marks[m].name for m in [lead] + members if m in marks and marks[m].name), "")
        person = people.get(mark.person_id) if mark.match in ("owner", "voice") else None
        assumed = "me" in members or (hint and lead in on_mic)
        # The owner is "Me" and takes no number, however they were found.
        if not assumed and not (person is not None and person["is_me"]):
            n += 1
        if typed:
            name = typed
        elif person is not None:
            name = "Me" if person["is_me"] else person["name"]
        elif assumed:
            name = "Me"
        else:
            name = f"Speaker {n}"
        guess = people.get(mark.person_id) if mark.match == "guess" and not typed else None
        out.append({
            "label": lead, "labels": members, "name": name, "typed": bool(typed),
            "person_id": person["id"] if person is not None and not typed else None,
            "me": not typed and (bool(person["is_me"]) if person is not None else assumed),
            "match": mark.match if mark.match and (person is not None or guess is not None or mark.match == "no") else None,
            "guess": {"person_id": guess["id"], "name": "you" if guess["is_me"] else guess["name"]} if guess is not None else None,
            "remembered": person is not None and any((m, person["id"]) in remembered for m in members),
        })
    return out


def speaker_names(t: Tx, client_id: str) -> dict[str, str]:
    """A name for every speaker label in a recording: the one the owner gave,
    the person a remembered voice named, or "Me" and "Speaker 1", "Speaker 2"
    in order of first speaking. A guess is never a name."""
    return {label: v["name"] for v in listing(t, client_id) for label in v["labels"]}


def count(t: Tx, client_id: str) -> int:
    """How many people are heard in a recording. A person heard on both
    tracks counts once."""
    return t.value(
        "SELECT COUNT(DISTINCT s.speaker) FROM segments s WHERE s.client_id = ? AND NOT EXISTS ("
        "SELECT 1 FROM speakers k WHERE k.client_id = s.client_id AND k.label = s.speaker AND k.same_as IS NOT NULL "
        "AND k.same_as != s.speaker AND EXISTS (SELECT 1 FROM segments x WHERE x.client_id = s.client_id "
        "AND x.speaker = k.same_as))", (client_id,))


def public(view: dict) -> dict:
    """One listed voice as the apps get it."""
    return {k: view[k] for k in ("label", "name", "person_id", "me", "match", "guess", "remembered")}


# --- the worker's stage ------------------------------------------------------

@dataclass
class Plan:
    talk: dict[str, Talk]
    asks: dict[str, dict[str, list[tuple[float, float]]]]      # track -> label -> stretches of its file
    have_samples: bool


def plan(t: Tx, client_id: str, only: list[str] | None = None) -> Plan:
    """What the stage needs before it asks the speech service anything.
    A voice the owner already named is left out: it is never measured again."""
    talk = talks(t, client_id)
    marks = _marks(t, client_id)
    taken = set()
    for members in join_by_time(talk).groups():
        if any(m in marks and marks[m].owners for m in members):
            taken.update(members)
    tracks = {r["name"]: r for r in t.all("SELECT name, offset_ms, cuts FROM tracks WHERE client_id = ? AND received = 1", (client_id,))}
    asks: dict[str, dict[str, list[tuple[float, float]]]] = {}
    for label, mine in talk.items():
        if (only is None and label in taken) or (only is not None and label not in only) or mine.track not in tracks:
            continue
        track = tracks[mine.track]
        ranges = alone_ranges(talk, label, track["offset_ms"], json.loads(track["cuts"]))
        if ranges:
            asks.setdefault(mine.track, {})[label] = ranges
    return Plan(talk, asks, t.one("SELECT 1 FROM voice_samples") is not None)


def _samples(t: Tx, model: str) -> dict[int, list[tuple[str, Voice]]]:
    out: dict[int, list[tuple[str, Voice]]] = {}
    for r in t.all("SELECT v.person_id, v.track, v.vector, v.mean, v.std, v.seconds FROM voice_samples v "
                   "JOIN people p ON p.id = v.person_id WHERE p.status = 'approved' AND v.model = ?", (model,)):
        out.setdefault(r["person_id"], []).append((r["track"], Voice(unpack(r["vector"]), r["seconds"], r["mean"], r["std"])))
    return out


def _best(voice: Voice, track: str, samples: list[tuple[str, Voice]]) -> float:
    """A voice against one person: their samples from the same kind of track
    first, any of their samples otherwise."""
    same = [v for kind, v in samples if kind == track]
    return max((score(voice, v) for v in (same or [v for _, v in samples])), default=-math.inf)


def settle(t: Tx, client_id: str, the_plan: Plan, heard: dict[str, tuple[str, Voice]], settings) -> dict:
    """Joins voices that are one person, names the ones a remembered voice
    fits, and stores a guess for the weaker fits. `heard` is label -> (model,
    voice) and is used here only. Returns counts for the log."""
    talk, marks = the_plan.talk, _marks(t, client_id)
    for label in talk:
        marks.setdefault(label, Mark())
    sets = join_by_time(talk)
    for a, (model_a, va) in heard.items():
        for b, (model_b, vb) in heard.items():
            if a not in talk or b not in talk or talk[a].track != "mic" or talk[b].track != "app" or model_a != model_b:
                continue
            if min(va.seconds, vb.seconds) >= MIN_NAME_SECONDS and score(va, vb) >= settings.voice_name_score:
                sets.join(a, b)

    # What the owner said moves to the label the group goes by. What an
    # earlier pass found is worked out again for every voice that was
    # measured this time, and kept as it is for a voice that was not.
    groups, named = [], set()
    for members in sets.groups():
        lead = _lead(talk, members)
        said = next((marks[m] for m in [lead] + members if marks[m].owners), None)
        refused = sorted({p for m in members for p in marks[m].refused})
        kept_no = next((marks[m] for m in [lead] + members if marks[m].match == "no"), None)
        before = next((marks[m] for m in [lead] + members if marks[m].match in ("voice", "guess")), None)
        for m in members:
            marks[m] = Mark(same_as=None if m == lead else lead)
        mark = marks[lead]
        mark.refused = refused
        if said is not None:
            mark.name = said.name
            if said.match == "owner":
                mark.person_id, mark.match = said.person_id, "owner"
        elif before is not None and not any(m in heard for m in members):
            mark.person_id, mark.match, mark.score = before.person_id, before.match, before.score
            if before.match == "voice":
                named.add(before.person_id)
        elif kept_no is not None:
            mark.person_id, mark.match = kept_no.person_id, "no"
        groups.append((lead, members))

    counts = {"named": 0, "guess": 0}
    samples: dict[str, dict[int, list[tuple[str, Voice]]]] = {}
    said_people = {marks[lead].person_id for lead, _ in groups if marks[lead].match == "owner"}
    found = []
    for lead, members in groups:
        mark = marks[lead]
        if mark.owners or not any(m in heard for m in members):
            continue
        best: dict[int, float] = {}
        seconds, one_voice = 0.0, True
        for m in members:
            if m not in heard:
                continue
            model, voice = heard[m]
            seconds = max(seconds, voice.seconds)
            one_voice = one_voice and not mixed(voice, settings)
            for person_id, theirs in samples.setdefault(model, _samples(t, model)).items():
                if person_id in mark.refused:
                    continue
                best[person_id] = max(best.get(person_id, -math.inf), _best(voice, talk[m].track, theirs))
        if not best:
            continue
        order = sorted(best.items(), key=lambda kv: -kv[1])
        (person_id, top), second = order[0], (order[1][1] if len(order) > 1 else -math.inf)
        if top < settings.voice_ask_score:
            continue
        sure = (top >= settings.voice_name_score and top - second >= settings.voice_lead
                and seconds >= MIN_NAME_SECONDS and person_id not in said_people and one_voice)
        found.append((top, lead, person_id, sure))
    # One person is one voice in a recording. The stronger fit keeps the name.
    for top, lead, person_id, sure in sorted(found, key=lambda f: -f[0]):
        mark = marks[lead]
        mark.person_id, mark.score = person_id, round(top, 3)
        if sure and person_id not in named:
            named.add(person_id)
            mark.match = "voice"
            counts["named"] += 1
        else:
            mark.match = "guess"
            counts["guess"] += 1
    # A name typed for a label that is gone from the transcript is kept, as before.
    _save(t, client_id, {label: m for label, m in marks.items() if label in talk or m.name})
    return counts


# --- what the owner does -----------------------------------------------------

def _group(t: Tx, client_id: str, label: str) -> tuple[str, list[str], dict[str, Mark]]:
    talk = talks(t, client_id)
    if label not in talk:
        raise not_found("No such speaker")
    marks = _marks(t, client_id)
    for lead, members in _stored_groups(talk, marks):
        if label in members:
            marks.setdefault(lead, Mark())
            return lead, members, marks
    raise not_found("No such speaker")


def _drop_samples_of(t: Tx, client_id: str, labels: list[str], keep_person: int | None = None) -> int:
    marks = ",".join("?" * len(labels))
    extra, args = ("AND person_id != ?", (keep_person,)) if keep_person is not None else ("", ())
    return t.execute(f"DELETE FROM voice_samples WHERE client_id = ? AND label IN ({marks}) {extra}",
                     (client_id, *labels, *args)).rowcount


def _one_voice(marks: dict[str, Mark], lead: str, person_id: int) -> None:
    """The owner said which voice is this person. Another voice in the same
    recording that a remembered voice had named for them goes back to a
    question."""
    for label, m in marks.items():
        if label != lead and m.match == "voice" and m.person_id == person_id:
            m.match = "guess"


def set_name(t: Tx, client_id: str, label: str, name: str) -> bool:
    """What the owner types for a voice. It is a label on this recording
    only. Typing over a person's name says this voice is not that person, so
    the link goes, and a sample this voice gave goes with it. Returns whether
    a sample was removed."""
    lead, members, marks = _group(t, client_id, label)
    mark = marks[lead]
    removed = 0
    for m in members:
        if m != lead and m in marks:
            marks[m].name = ""
    mark.name = name
    if name:
        if mark.match in ("owner", "voice", "guess"):
            removed = _drop_samples_of(t, client_id, members)
            mark.person_id, mark.match, mark.score = None, None, None
    _save(t, client_id, marks)
    if removed:
        unname(t)
    return removed > 0


def link(t: Tx, client_id: str, label: str, person_id: int) -> bool:
    """The owner says who a voice is. Returns whether a sample given to
    somebody else by this voice was removed."""
    if t.one("SELECT 1 FROM people WHERE id = ? AND status = 'approved'", (person_id,)) is None:
        raise not_found("No such person")
    lead, members, marks = _group(t, client_id, label)
    for m in members:
        if m in marks:
            marks[m].name = ""
    mark = marks[lead]
    mark.name, mark.person_id, mark.match, mark.score = "", person_id, "owner", None
    mark.refused = [p for p in mark.refused if p != person_id]
    _one_voice(marks, lead, person_id)
    removed = _drop_samples_of(t, client_id, members, keep_person=person_id)
    _save(t, client_id, marks)
    if removed:
        unname(t)
    return removed > 0


def answer(t: Tx, client_id: str, label: str, yes: bool) -> tuple[int, bool]:
    """Yes or no to a guess or to a name a remembered voice gave. A no also
    takes back what the owner said earlier about this voice, and removes a
    sample it gave. Returns the person the answer is about, and whether a
    sample was removed."""
    lead, members, marks = _group(t, client_id, label)
    mark = marks[lead]
    answerable = ("guess", "voice") if yes else ("guess", "voice", "owner")
    if mark.match not in answerable or mark.person_id is None or mark.name:
        raise ApiError(409, "no_guess", "There is no guess to answer for this voice")
    person_id, removed = mark.person_id, 0
    if yes:
        mark.match, mark.score = "owner", None
        _one_voice(marks, lead, person_id)
    else:
        mark.match, mark.score = "no", None
        mark.refused.append(person_id)
        removed = _drop_samples_of(t, client_id, members)
    _save(t, client_id, marks)
    if removed:
        unname(t)
    return person_id, removed > 0


def me_person(t: Tx) -> int:
    """The person who is the owner. Made the first time it is needed."""
    row = t.one("SELECT id FROM people WHERE is_me = 1")
    if row:
        return row["id"]
    row = t.one("SELECT id FROM people WHERE name_key = ?", (fold("Me"),))
    if row:
        t.execute("UPDATE people SET is_me = 1, status = 'approved', origin = 'manual' WHERE id = ?", (row["id"],))
        return row["id"]
    return t.execute("INSERT INTO people(name, name_key, status, origin, created_ms, is_me) "
                     "VALUES('Me', ?, 'approved', 'manual', ?, 1)", (fold("Me"), now_ms())).lastrowid


def unname(t: Tx) -> None:
    """A name or a guess that a remembered voice gave does not outlive the
    last sample of that voice."""
    t.execute("UPDATE speakers SET person_id = NULL, match = NULL, score = NULL WHERE match IN ('voice', 'guess') "
              "AND (person_id IS NULL OR person_id NOT IN (SELECT person_id FROM voice_samples))")
    t.execute("DELETE FROM speakers WHERE name = '' AND match IS NULL AND same_as IS NULL AND refused = '[]'")


def store(t: Tx, client_id: str, person_id: int, heard: list[tuple[str, str, str, Voice]]) -> int:
    """Keeps one sample per (label, track, model, voice) for a person. A
    voice in a recording belongs to one person, so older samples from the
    same voice are replaced. The person is the owner's deliberate choice from
    now on, whatever first brought them in."""
    for label, track, model, voice in heard:
        t.execute("DELETE FROM voice_samples WHERE client_id = ? AND label = ?", (client_id, label))
        t.execute("INSERT INTO voice_samples(person_id, client_id, label, track, model, vector, mean, std, seconds, created_ms) "
                  "VALUES(?,?,?,?,?,?,?,?,?,?)",
                  (person_id, client_id, label, track, model, pack(voice.vector), voice.mean, voice.std, voice.seconds, now_ms()))
        old = t.all("SELECT id FROM voice_samples WHERE person_id = ? AND track = ? ORDER BY created_ms DESC, id DESC "
                    "LIMIT -1 OFFSET ?", (person_id, track, MAX_SAMPLES))
        for row in old:
            t.execute("DELETE FROM voice_samples WHERE id = ?", (row["id"],))
    if heard:
        t.execute("UPDATE people SET origin = 'manual' WHERE id = ?", (person_id,))
    return len(heard)


def queue_recent(t: Tx, except_id: str | None = None) -> int:
    """After a voice was remembered: finished Work recordings that still have
    their sound are looked at again, so the person is found in them too."""
    return t.execute(
        "UPDATE recordings SET need_voices = 1 WHERE mode = 'work' AND hold IS NULL AND status = 'done' "
        "AND audio_deleted_ms IS NULL AND client_id != ?", (except_id or "",)).rowcount


def remove_sample(t: Tx, sample_id: int) -> bool:
    found = t.execute("DELETE FROM voice_samples WHERE id = ?", (sample_id,)).rowcount > 0
    if found:
        unname(t)
    return found


def forget_voice(t: Tx, person_id: int) -> bool:
    """Removes everything remembered about one person's voice. The person and
    the facts about them stay."""
    if t.one("SELECT 1 FROM people WHERE id = ?", (person_id,)) is None:
        return False
    t.execute("DELETE FROM voice_samples WHERE person_id = ?", (person_id,))
    unname(t)
    return True


def forget_person(t: Tx, person_id: int) -> None:
    """Before a person is removed: nothing in any recording points at them."""
    t.execute("UPDATE speakers SET person_id = NULL, match = NULL, score = NULL WHERE person_id = ?", (person_id,))
    t.execute("DELETE FROM voice_samples WHERE person_id = ?", (person_id,))
    unname(t)


def drop_found(t: Tx, client_id: str) -> None:
    """After part of a recording was forgotten: the samples it gave go, and
    so does every name or guess a remembered voice gave in it. What the owner
    said about a voice stays."""
    t.execute("DELETE FROM voice_samples WHERE client_id = ?", (client_id,))
    t.execute("UPDATE speakers SET person_id = NULL, match = NULL, score = NULL "
              "WHERE client_id = ? AND match IN ('voice', 'guess')", (client_id,))
    unname(t)


def drop_of_recording(t: Tx, client_id: str) -> None:
    """A recording that is no longer an open Work recording gives nothing to
    voices: the samples it gave go, and so does every match made in it. What
    the owner said about a voice stays as a plain name on that recording."""
    t.execute("DELETE FROM voice_samples WHERE client_id = ?", (client_id,))
    for r in t.all("SELECT s.label, p.name, p.is_me FROM speakers s JOIN people p ON p.id = s.person_id "
                   "WHERE s.client_id = ? AND s.match = 'owner' AND s.name = ''", (client_id,)):
        t.execute("UPDATE speakers SET name = ? WHERE client_id = ? AND label = ?",
                  ("Me" if r["is_me"] else r["name"], client_id, r["label"]))
    t.execute("UPDATE speakers SET person_id = NULL, match = NULL, score = NULL, refused = '[]' WHERE client_id = ?",
              (client_id,))
    t.execute("UPDATE recordings SET need_voices = 0 WHERE client_id = ?", (client_id,))
    unname(t)


# --- remembering a voice, from the page or an app -----------------------------

def _ask(t: Tx, audio, settings, client_id: str, label: str):
    """Checks that a voice can be remembered and says what to send."""
    rec = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
    if rec is None:
        raise not_found()
    _, members, _ = _group(t, client_id, label)
    if not allowed(rec):
        raise ApiError(409, "not_work", "A voice is remembered from Work recordings only, never from a Private one "
                                        "or one that waits for your answer")
    if not settings.voices:
        raise ApiError(409, "voices_off", "Voices are switched off on this server")
    the_plan = plan(t, client_id, only=members)
    tracks = {the_plan.talk[m].track for m in members}
    if rec["audio_deleted_ms"] is not None or not any(audio.has(client_id, track) for track in tracks):
        raise ApiError(409, "no_sound", "The sound of this recording was removed, so its voices cannot be remembered")
    asks = {track: labels for track, labels in the_plan.asks.items() if audio.has(client_id, track)}
    if not asks:
        raise ApiError(409, "too_short", "There is too little of this voice on its own to remember it")
    return rec["generation"], asks


async def remember(state, client_id: str, label: str, person_id: int) -> int:
    """Measures one voice now and keeps it for a person. Returns how many
    samples were kept. The numbers go from the speech service into the
    database and nowhere else."""
    with state.db.tx() as t:
        generation, asks = _ask(t, state.audio, state.settings, client_id, label)
    heard = []
    try:
        for track, labels in asks.items():
            got = await state.worker.speech.voices(state.audio.path(client_id, track), track, labels)
            heard += [(name, track, got.model, voice) for name, voice in got.voices.items() if name in labels]
    except SpeechError:
        raise ApiError(503, "speech_unavailable", "The speech service did not answer, so the voice was not remembered") from None
    if not heard:
        raise ApiError(409, "too_short", "There is too little of this voice on its own to remember it")
    if any(mixed(voice, state.settings) for _, _, _, voice in heard):
        raise ApiError(409, "mixed_voice", "This sounds like more than one person, so the voice was not remembered. "
                                           "Try a recording where they are easier to tell apart.")
    with state.db.tx() as t:
        rec = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
        if rec is None or rec["generation"] != generation or not allowed(rec):
            raise ApiError(409, "changed", "This recording changed meanwhile. Try again.")
        if t.one("SELECT 1 FROM people WHERE id = ? AND status = 'approved'", (person_id,)) is None:
            raise not_found("No such person")
        kept = store(t, client_id, person_id, heard)
        queue_recent(t, client_id)
    state.worker.wake()
    return kept


async def act(state, client_id: str, label: str, body) -> dict:
    """One change to one voice, as the owner asked for it:

      {"name": "text"} or {"name": null}       a name on this recording only
      {"name": "text", "remember": true}        that person, added if new, and their voice remembered
      {"person_id": 3, "remember": true|false}  this voice is that person
      {"me": true, "remember": true|false}      this voice is the owner
      {"confirm": true|false}                   yes or no to a guess or to a name a voice gave

    Returns what happened, for the message on the page."""
    if not isinstance(body, dict):
        raise bad_request("The body must be a JSON object")
    remember_it = body.get("remember", False)
    if not isinstance(remember_it, bool):
        raise bad_request("remember must be true or false")
    out = {"remembered": 0, "sample_removed": False}
    purge = False

    if "confirm" in body:
        if not isinstance(body["confirm"], bool):
            raise bad_request("confirm must be true or false")
        with state.db.tx() as t:
            person_id, out["sample_removed"] = answer(t, client_id, label, body["confirm"])
        if body["confirm"]:
            # The person has a remembered voice already, by the owner's
            # choice. A confirmed match adds to it when the sound allows.
            try:
                out["remembered"] = await remember(state, client_id, label, person_id)
            except ApiError as e:
                if e.status not in (409, 503):
                    raise
        return out

    if body.get("me") is True or "person_id" in body or (remember_it and isinstance(body.get("name"), str)):
        with state.db.tx() as t:
            if body.get("me") is True:
                person_id = me_person(t)
            elif "person_id" in body:
                person_id = body["person_id"]
                if isinstance(person_id, bool) or not isinstance(person_id, int):
                    raise bad_request("person_id must be the id of a person")
            else:
                from . import memory            # imported late: memory does not know voices
                name = " ".join(body["name"].split())[:60]
                person_id = memory.add_person(t, name) if name else None
                if person_id is None:
                    raise bad_request("That does not look like a name")
            if remember_it:
                _ask(t, state.audio, state.settings, client_id, label)      # refuse before anything changes
            purge = link(t, client_id, label, person_id)
        out["sample_removed"] = purge
        if remember_it:
            out["remembered"] = await remember(state, client_id, label, person_id)
        return out

    if "name" in body:
        name = body["name"]
        if name is not None and not isinstance(name, str):
            raise bad_request("name must be text or null")
        name = " ".join((name or "").split())
        if len(name) > 60:
            raise bad_request("name must be at most 60 characters")
        with state.db.tx() as t:
            out["sample_removed"] = set_name(t, client_id, label, name)
        return out

    raise bad_request("Send name, person_id, me or confirm")


# --- for the pages and the apps ------------------------------------------------

def people(t: Tx) -> list[dict]:
    """Approved people, for the lists that offer them."""
    return [{"id": r["id"], "name": r["name"], "me": bool(r["is_me"]), "voice_samples": r["n"]} for r in t.all(
        "SELECT p.id, p.name, p.is_me, (SELECT COUNT(*) FROM voice_samples v WHERE v.person_id = p.id) AS n "
        "FROM people p WHERE p.status = 'approved' ORDER BY p.name COLLATE NOCASE")]


def samples_of(t: Tx, person_id: int) -> list[dict]:
    return [{"id": r["id"], "rec": r["client_id"], "title": r["title"], "started_at": r["started_at"],
             "track": r["track"], "seconds": round(r["seconds"])} for r in t.all(
        "SELECT v.id, v.client_id, v.track, v.seconds, r.title, r.started_at FROM voice_samples v "
        "JOIN recordings r ON r.client_id = v.client_id WHERE v.person_id = ? ORDER BY v.created_ms DESC, v.id DESC",
        (person_id,))]
