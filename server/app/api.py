# SPDX-License-Identifier: LicenseRef-Akroa
"""API version 1, the part both apps speak. docs/api.md is the contract."""
from __future__ import annotations

import hashlib
import json
import os
import re
from typing import Any

from fastapi import APIRouter, Body, Depends, Request
from fastapi.responses import JSONResponse, Response
from starlette.requests import ClientDisconnect

from . import API_VERSION, companies, gate, hides, pointnames, purge, voices
from .auth import require_app
from .errors import ApiError, bad_request, not_found
from .store import TRACK_NAMES, is_client_id
from .text import fts_query, now_ms, parse_time, to_ms

router = APIRouter(prefix="/api/v1", dependencies=[Depends(require_app)])

_SHA = re.compile(r"^[0-9a-f]{64}$")
CHUNK = 1 << 16


def view(row) -> dict:
    return {"client_id": row["client_id"], "status": gate.shown(row), "reason": gate.reason(row),
            "mode": row["mode"], "title": row["title"], "error": row["error"]}


def missing_tracks(t, client_id: str) -> list[str]:
    rows = t.all("SELECT name FROM tracks WHERE client_id = ? AND received = 0", (client_id,))
    return sorted((r["name"] for r in rows), key=TRACK_NAMES.index)


def _client_id(value: str) -> str:
    """Ids in the path. Anything that is not a UUID cannot be a recording."""
    value = value.lower()
    if not is_client_id(value):
        raise not_found()
    return value


def _int(obj: dict, key: str, minimum: int | None = None) -> int:
    value = obj.get(key)
    if isinstance(value, bool) or not isinstance(value, int):
        raise bad_request(f"{key} must be a whole number")
    if minimum is not None and value < minimum:
        raise bad_request(f"{key} must be at least {minimum}")
    return value


def _time(obj: dict, key: str) -> tuple[str, int]:
    value = obj.get(key)
    try:
        return value, to_ms(parse_time(value))
    except ValueError:
        raise bad_request(f"{key} must be an RFC 3339 time with an offset") from None


def parse_registration(body: Any, max_bytes: int) -> dict:
    if not isinstance(body, dict):
        raise bad_request("The body must be a JSON object")
    client_id = body.get("client_id")
    if not isinstance(client_id, str) or not is_client_id(client_id.lower()):
        raise bad_request("client_id must be a UUID")
    started_at, started_ms = _time(body, "started_at")
    ended_at, ended_ms = _time(body, "ended_at")
    if ended_ms < started_ms:
        raise bad_request("ended_at is before started_at")
    if body.get("mode") not in ("work", "private"):
        raise bad_request("mode must be work or private")
    if body.get("source") not in ("call", "room"):
        raise bad_request("source must be call or room")
    apps = body.get("apps", [])
    if not isinstance(apps, list) or len(apps) > 50:
        raise bad_request("apps must be a list")
    clean_apps = []
    for app in apps:
        if not isinstance(app, dict) or not isinstance(app.get("bundle_id"), str) or not isinstance(app.get("name"), str):
            raise bad_request("each app needs a bundle_id and a name")
        clean_apps.append({"bundle_id": app["bundle_id"][:200], "name": app["name"][:200]})
    previous = body.get("previous_client_id")
    if previous is not None:
        if not isinstance(previous, str) or not is_client_id(previous.lower()):
            raise bad_request("previous_client_id must be a UUID or null")
        previous = previous.lower()
    tracks = body.get("tracks")
    if not isinstance(tracks, list) or not tracks:
        raise bad_request("tracks must list at least one track")
    clean_tracks, seen = [], set()
    for track in tracks:
        if not isinstance(track, dict):
            raise bad_request("each track must be an object")
        name = track.get("name")
        if name not in TRACK_NAMES:
            raise bad_request("a track's name must be mic or app")
        if name in seen:
            raise bad_request(f"the track {name} is listed twice")
        seen.add(name)
        if track.get("format") != "aac":
            raise bad_request("a track's format must be aac")
        sha = track.get("sha256")
        if not isinstance(sha, str) or not _SHA.match(sha.lower()):
            raise bad_request("a track's sha256 must be 64 hex characters")
        size = _int(track, "bytes", 0)
        if size > max_bytes:
            raise ApiError(413, "too_large", f"A track may be at most {max_bytes} bytes")
        clean_tracks.append({
            "name": name, "format": "aac", "sample_rate": _int(track, "sample_rate", 1),
            "channels": _int(track, "channels", 1), "duration_ms": _int(track, "duration_ms", 0),
            "offset_ms": _int(track, "offset_ms"), "bytes": size, "sha256": sha.lower(),
        })
    return {
        "client_id": client_id.lower(), "started_at": started_at, "ended_at": ended_at,
        "started_ms": started_ms, "ended_ms": ended_ms, "mode": body["mode"], "source": body["source"],
        "apps": clean_apps, "previous_client_id": previous, "tracks": clean_tracks,
    }


@router.get("/health")
def health():
    return {"status": "ok", "api": API_VERSION}


@router.post("/recordings")
def register(request: Request, body: Any = Body(None)):
    state = request.app.state
    reg = parse_registration(body, state.settings.max_track_bytes)
    cid = reg["client_id"]
    with state.db.tx() as t:
        if t.one("SELECT 1 FROM tombstones WHERE client_id = ?", (cid,)):
            raise ApiError(410, "deleted", "This recording was deleted and cannot be sent again")
        row = t.one("SELECT status, hold FROM recordings WHERE client_id = ?", (cid,))
        if row is not None:
            # Known already. Nothing about it changes: the first registration stands.
            return JSONResponse({"client_id": cid, "status": gate.shown(row), "missing_tracks": missing_tracks(t, cid)})
        work = reg["mode"] == "work"
        settings = state.settings
        t.execute(
            "INSERT INTO recordings(client_id, started_at, ended_at, started_ms, ended_ms, mode, source, apps, "
            "previous_client_id, need_memory, need_check, hold, created_ms) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (cid, reg["started_at"], reg["ended_at"], reg["started_ms"], reg["ended_ms"], reg["mode"], reg["source"],
             json.dumps(reg["apps"]), reg["previous_client_id"], 1 if work else 0,
             1 if work and settings.personal_check else 0,
             "private" if not work and settings.private_processing == "off" else None, now_ms()))
        for tr in reg["tracks"]:
            t.execute(
                "INSERT INTO tracks(client_id, name, format, sample_rate, channels, duration_ms, offset_ms, bytes, sha256) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (cid, tr["name"], tr["format"], tr["sample_rate"], tr["channels"], tr["duration_ms"], tr["offset_ms"],
                 tr["bytes"], tr["sha256"]))
        return JSONResponse({"client_id": cid, "status": "receiving", "missing_tracks": missing_tracks(t, cid)},
                            status_code=201)


@router.put("/recordings/{client_id}/tracks/{name}")
async def put_track(client_id: str, name: str, request: Request):
    state = request.app.state
    cid = _client_id(client_id)
    if name not in TRACK_NAMES:
        raise not_found("No such track")
    with state.db.tx() as t:
        if t.one("SELECT 1 FROM recordings WHERE client_id = ?", (cid,)) is None:
            raise not_found()
        track = t.one("SELECT * FROM tracks WHERE client_id = ? AND name = ?", (cid, name))
    if track is None:
        raise not_found("No such track")
    header = (request.headers.get("x-content-sha256") or "").strip().lower()
    if not _SHA.match(header):
        raise bad_request("X-Content-SHA256 must be the SHA-256 of the body, in hex")

    # The body goes to a side file while it is hashed. It becomes the track
    # only if all of it arrived and both hashes agree.
    part = state.audio.new_part(cid, name)
    digest, size, too_long = hashlib.sha256(), 0, False
    try:
        with open(part, "wb") as f:
            async for chunk in request.stream():
                size += len(chunk)
                if size > track["bytes"]:
                    too_long = True
                    break
                digest.update(chunk)
                f.write(chunk)
            f.flush()
            os.fsync(f.fileno())
    except ClientDisconnect:
        part.unlink(missing_ok=True)
        return Response(status_code=400)
    except BaseException:
        part.unlink(missing_ok=True)
        raise

    actual = digest.hexdigest()
    problem = None
    if too_long or size != track["bytes"]:
        problem = "The body is not the size that was registered"
    elif actual != header:
        problem = "The body does not match X-Content-SHA256"
    elif actual != track["sha256"]:
        problem = "The body does not match the sha256 that was registered for this track"
    if problem:
        part.unlink(missing_ok=True)
        raise ApiError(422, "hash_mismatch", problem)

    with state.db.tx() as t:
        current = t.one("SELECT received FROM tracks WHERE client_id = ? AND name = ?", (cid, name))
        if current is None:
            # Deleted while the bytes were on their way.
            part.unlink(missing_ok=True)
            if t.one("SELECT 1 FROM recordings WHERE client_id = ?", (cid,)) is None:
                state.audio.remove_recording(cid)
            raise not_found()
        if current["received"]:
            # Sent before. The copy we hold may have been cut by a forget
            # since, so it is left alone.
            part.unlink(missing_ok=True)
        else:
            state.audio.commit(part, cid, name)
            t.execute("UPDATE tracks SET received = 1 WHERE client_id = ? AND name = ?", (cid, name))
    return {"name": name, "bytes": size, "sha256": actual}


@router.post("/recordings/{client_id}/complete")
def complete(client_id: str, request: Request):
    state = request.app.state
    cid = _client_id(client_id)
    purged = False
    with state.db.tx() as t:
        row = t.one("SELECT status, hold FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        missing = missing_tracks(t, cid)
        if missing:
            return JSONResponse({"confirmed": False, "missing_tracks": missing}, status_code=409)
        status = gate.shown(row)
        if status == "receiving":
            # A stretch that was forgotten before this recording arrived is cut
            # out now, before anything listens to it.
            result = purge.apply_windows(t, state.audio, cid, purge.all_windows(t))
            purged = result != "untouched"
            if result == "deleted":
                status = "done"
            else:
                t.execute("UPDATE recordings SET status = 'queued', completed_ms = ? WHERE client_id = ?",
                          (now_ms(), cid))
                status = gate.shown(t.one("SELECT status, hold FROM recordings WHERE client_id = ?", (cid,)))
    if purged:
        purge.after_purge(state.db, state.backups)
    state.worker.wake()
    if status == "done" and purged:
        # All of it fell inside a stretch the owner asked to forget. Nothing
        # is kept, and the id stays dead. The app drops its copy and its card.
        return {"confirmed": True, "status": "done", "gone": True}
    return {"confirmed": True, "status": status}


# --- every recording, for an app that shows more than what it sent itself ------

LIST_MAX = 100


def summary(t, row) -> dict:
    """One recording as a row of a list: what it is, when, how long, and how
    much the server made of it. No words from it."""
    cid = row["client_id"]
    return view(row) | {
        "started_at": row["started_at"], "ended_at": row["ended_at"],
        "length_ms": max(0, row["ended_ms"] - row["started_ms"]),
        "source": row["source"], "apps": [a["name"] for a in json.loads(row["apps"] or "[]")],
        "speakers": voices.count(t, cid),
        "points": t.value("SELECT COUNT(*) FROM points WHERE client_id = ?", (cid,)),
        "companies": companies.of_recording(t, row),
    }


def _mode(value) -> str | None:
    if value in (None, "", "all"):
        return None
    if value not in ("work", "private"):
        raise bad_request("mode must be work, private or all")
    return value


def _cursor(value: str | None) -> tuple[int, str] | None:
    """Where the page before this one ended: the start time and the id of its
    last recording."""
    if not value:
        return None
    ms, _, cid = value.partition(":")
    if not ms.isdigit() or not is_client_id(cid):
        raise bad_request("before is not a cursor this server gave")
    return int(ms), cid


@router.get("/recordings")
def list_recordings(request: Request, before: str | None = None, limit: int = 50, mode: str | None = None):
    """Every recording on the server, newest first, whichever device sent it.
    The app token is the owner's, so Private recordings are listed too."""
    limit = max(1, min(LIST_MAX, limit))
    where, args = ["1=1"], []
    if (m := _mode(mode)) is not None:
        where.append("mode = ?")
        args.append(m)
    if (at := _cursor(before)) is not None:
        where.append("(started_ms < ? OR (started_ms = ? AND client_id < ?))")
        args += [at[0], at[0], at[1]]
    with request.app.state.db.tx() as t:
        rows = t.all(f"SELECT * FROM recordings WHERE {' AND '.join(where)} "
                     "ORDER BY started_ms DESC, client_id DESC LIMIT ?", (*args, limit + 1))
        more, rows = len(rows) > limit, rows[:limit]
        return {"recordings": [summary(t, r) for r in rows],
                "next": f'{rows[-1]["started_ms"]}:{rows[-1]["client_id"]}' if more else None,
                "total": t.value("SELECT COUNT(*) FROM recordings")}


@router.post("/search")
def search(request: Request, body: Any = Body(None)):
    """Recordings by a word in the title, and lines by what was said. The words
    come in the body: an address ends up in the log of any proxy in front."""
    if not isinstance(body, dict) or not isinstance(body.get("q"), str):
        raise bad_request("q must be text")
    q, mode = body["q"].strip()[:200], _mode(body.get("mode"))
    if not q:
        return {"recordings": [], "lines": [], "from": []}
    where, args = ("r.mode = ?", [mode]) if mode else ("1=1", [])
    with request.app.state.db.tx() as t:
        lines, query = [], fts_query(q)
        if query:
            names: dict[str, dict] = {}
            for r in t.all(
                    "SELECT s.client_id, s.idx, s.speaker, s.text, s.start_ms, r.title, r.started_at, r.mode "
                    "FROM lines_fts JOIN segments s ON s.id = lines_fts.rowid AND s.hidden = 0 "
                    "JOIN recordings r ON r.client_id = s.client_id "
                    f"WHERE lines_fts MATCH ? AND {where} ORDER BY r.started_ms DESC, s.idx LIMIT 80", (query, *args)):
                who = names.setdefault(r["client_id"], voices.speaker_names(t, r["client_id"]))
                lines.append({"client_id": r["client_id"], "n": r["idx"] + 1, "start_ms": r["start_ms"],
                              "speaker": who.get(r["speaker"], "Speaker"), "text": r["text"],
                              "title": r["title"], "started_at": r["started_at"], "mode": r["mode"]})
        like = "%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        rows = t.all(f"SELECT * FROM recordings r WHERE {where} AND r.title LIKE ? ESCAPE '\\' "
                     "ORDER BY r.started_ms DESC LIMIT 20", (*args, like))
        # The recordings the lines are in, so an app can open one it has not listed yet.
        ids = list(dict.fromkeys(x["client_id"] for x in lines))
        sources = [summary(t, t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))) for cid in ids]
        return {"recordings": [summary(t, r) for r in rows], "lines": lines, "from": sources}


@router.get("/recordings/{client_id}")
def get_recording(client_id: str, request: Request):
    cid = _client_id(client_id)
    with request.app.state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
    if row is None:
        raise not_found()
    return view(row)


def result(t, row) -> dict:
    """What the server made of a recording: the status fields, the lines, the
    points with the company each is about, the companies it covers, and the
    people heard in it."""
    cid = row["client_id"]
    heard = voices.listing(t, cid, row)
    names = {label: v["name"] for v in heard for label in v["labels"]}
    segments = t.all("SELECT * FROM segments WHERE client_id = ? ORDER BY idx", (cid,))
    number = {s["id"]: s["idx"] + 1 for s in segments}
    # A line in a part that was cut is not sent. The cuts are, so an app can
    # show where they are and offer to take one back.
    lines = [{"n": s["idx"] + 1, "start_ms": s["start_ms"], "end_ms": s["end_ms"],
              "speaker": names.get(s["speaker"], "Speaker"), "label": s["speaker"],
              "text": "" if s["failed"] else s["text"], "failed": bool(s["failed"])} for s in segments if not s["hidden"]]
    tagged = companies.may_tag(row)
    known = companies.names(t) if tagged else {}
    points = [{"id": p["id"], "text": p["text"], "lines": [number[i] for i in json.loads(p["lines"]) if i in number],
               "company_id": p["company_id"] if p["company_id"] in known else None,
               "company": known.get(p["company_id"]), "company_manual": tagged and bool(p["company_manual"])}
              for p in t.all("SELECT * FROM points WHERE client_id = ? ORDER BY idx", (cid,))]
    return view(row) | {"lines": lines, "points": points, "companies": companies.of_recording(t, row),
                        "speakers": [voices.public(v) for v in heard],
                        "cuts": hides.listing(t, cid), "points_stale": bool(row["points_stale"]),
                        "language": row["language"], "speaker_counts": json.loads(row["speaker_counts"] or "{}"),
                        "length_ms": max(0, row["ended_ms"] - row["started_ms"])}


@router.get("/recordings/{client_id}/result")
def get_result(client_id: str, request: Request):
    """For the app that sent the recording. The app token is the owner's, so
    a Private recording is answered too. The MCP token never gets here."""
    cid = _client_id(client_id)
    with request.app.state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        return result(t, row)


async def set_speaker(state, cid: str, label: str, body: Any) -> dict:
    """One change to one voice of a recording. Shared with the web page.
    Returns what happened: how many voice samples were kept, and whether one
    was removed."""
    done = await voices.act(state, cid, label, body)
    with state.db.tx() as t:
        # A name on one recording, or a person who is heard in many.
        pointnames.follow_all(t) if isinstance(body, dict) and set(body) - {"name"} else pointnames.follow(t, cid)
    if done["sample_removed"]:
        purge.after_purge(state.db, state.backups)      # a removed voice sample leaves the disk too
    return done


@router.put("/recordings/{client_id}/speakers/{label}")
async def put_speaker(client_id: str, label: str, request: Request, body: Any = Body(None)):
    """Names a voice, says who it is, remembers it, or answers a guess.
    For the owner's apps. The MCP token never gets here."""
    cid = _client_id(client_id)
    state = request.app.state
    with state.db.tx() as t:
        if t.one("SELECT 1 FROM recordings WHERE client_id = ?", (cid,)) is None:
            raise not_found()
    await set_speaker(state, cid, label, body)
    with state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        return result(t, row)


# --- cutting parts out, and running a recording again ------------------------

def set_cut(state, cid: str, body: Any = None, cut_id: int | None = None) -> None:
    """Cuts a stretch out of a recording, or with `cut_id` takes a cut back.
    Shared with the web page."""
    with state.db.tx() as t:
        hides.remove(t, cid, cut_id) if cut_id is not None else hides.add(t, cid, body)


# The languages offered for "hear it again". The speech model knows more, and
# any two or three letter code is passed on as it is.
LANGUAGES = {"ar": "Arabic", "en": "English", "fr": "French", "de": "German", "es": "Spanish", "it": "Italian",
             "pt": "Portuguese", "tr": "Turkish", "ru": "Russian", "hi": "Hindi", "zh": "Chinese", "ja": "Japanese",
             "ko": "Korean"}
MAX_SPEAKERS = 8


def again(state, cid: str, body: Any) -> dict:
    """Runs one part of the work on a recording again. Shared with the web page.

      {"what": "points"}                 the points, from the transcript as it stands
      {"what": "points", "company": 3}   the same, after giving all of it to one company (or "none")
      {"what": "speakers"}               looks for the remembered voices again. Nothing is heard again.
      {"what": "speakers", "speakers": {"mic": 2, "app": 1}}
                                         tells that many people apart per track. The sound is heard again.
      {"what": "transcript", "language": "ar"}
                                         hears the sound again, in one language or with "auto" in
                                         whatever each piece is in. "speakers" may be given too.

    Hearing again replaces the lines: fixes made by hand are lost, the names
    typed for voices stay where the same voice is found again, and memory
    from this recording is made again. Cuts stay."""
    if not isinstance(body, dict) or body.get("what") not in ("points", "speakers", "transcript"):
        raise bad_request("what must be points, speakers or transcript")
    what = body["what"]
    language, counts = None, None
    if "language" in body and what == "transcript":
        language = body["language"]
        if language in (None, "", "auto"):
            language = ""
        elif not (isinstance(language, str) and 2 <= len(language) <= 3 and language.isascii() and language.isalpha()):
            raise bad_request("language must be auto or a language code like ar or en")
        else:
            language = language.lower()
    if "speakers" in body and what in ("speakers", "transcript"):
        counts = body["speakers"]
        if not isinstance(counts, dict) or not set(counts) <= set(TRACK_NAMES):
            raise bad_request("speakers must name tracks: " + ", ".join(TRACK_NAMES))
        for name, n in counts.items():
            if n is not None and (isinstance(n, bool) or not isinstance(n, int) or not 1 <= n <= MAX_SPEAKERS):
                raise bad_request(f"The number of speakers must be 1 to {MAX_SPEAKERS}, or null to let the server find it")
        counts = {name: n for name, n in counts.items() if n is not None}
    hear = what == "transcript" or counts is not None
    if what == "points" and "company" in body:
        set_company(state, cid, {"company_id": None if body["company"] in (None, "none") else body["company"]})
    with state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        if row["status"] not in ("done", "failed"):
            raise ApiError(409, "busy", "This recording is still being worked on")
        if row["hold"] is not None:
            raise ApiError(409, "held", "This recording is waiting for your answer first")
        if hear:
            if row["audio_deleted_ms"] is not None:
                raise ApiError(409, "no_sound", "The sound of this recording was removed, so it cannot be heard again")
            if language is not None:
                t.execute("UPDATE recordings SET language = ? WHERE client_id = ?", (language or None, cid))
            if counts is not None:
                t.execute("UPDATE recordings SET speaker_counts = ? WHERE client_id = ?", (json.dumps(counts) if counts else None, cid))
            # The facts point at lines that are about to be replaced, so the
            # memory from this recording is made again with them.
            purge.drop_memory_of(t, cid)
            t.execute(
                "UPDATE recordings SET status = 'queued', error = NULL, attempts = 0, next_attempt_ms = NULL, "
                "need_transcribe = 1, need_points = 1, need_memory = (mode = 'work'), generation = generation + 1 "
                "WHERE client_id = ?", (cid,))
        elif what == "speakers":
            # A finished recording with this mark is looked at again by the
            # worker and stays finished all the while.
            if not voices.allowed(row):
                raise ApiError(409, "not_work", "Voices are only looked for in Work recordings")
            t.execute("UPDATE recordings SET need_voices = 1 WHERE client_id = ?", (cid,))
        else:
            t.execute(
                "UPDATE recordings SET status = 'queued', error = NULL, attempts = 0, next_attempt_ms = NULL, "
                "need_points = 1, generation = generation + 1 WHERE client_id = ?", (cid,))
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
    state.worker.wake()
    return view(row)


def _result(request: Request, cid: str) -> dict:
    with request.app.state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        return result(t, row)


@router.post("/recordings/{client_id}/cuts")
def post_cut(client_id: str, request: Request, body: Any = Body(None)):
    """Cuts a stretch out: {"start_ms", "end_ms"} from the start of the
    recording, or {"from_line", "to_line"}. The sound is not touched."""
    cid = _client_id(client_id)
    set_cut(request.app.state, cid, body)
    return _result(request, cid)


@router.delete("/recordings/{client_id}/cuts/{cut_id}")
def delete_cut(client_id: str, cut_id: int, request: Request):
    """Takes a cut back."""
    cid = _client_id(client_id)
    set_cut(request.app.state, cid, cut_id=cut_id)
    return _result(request, cid)


@router.post("/recordings/{client_id}/again")
def post_again(client_id: str, request: Request, body: Any = Body(None)):
    """Runs the transcript, the speakers or the points again."""
    return again(request.app.state, _client_id(client_id), body)


@router.get("/people")
def list_people(request: Request):
    """The people the owner approved, for the list an app offers when a
    voice is named. `voice_samples` is how many samples of their voice are
    remembered. The samples themselves are never sent anywhere."""
    with request.app.state.db.tx() as t:
        return {"people": voices.people(t)}


@router.get("/companies")
def list_companies(request: Request):
    """The owner's companies, by name. The apps read this list. It is made
    and changed on the web page."""
    with request.app.state.db.tx() as t:
        return {"companies": companies.listing(t)}


def _company_body(t, body: Any) -> int | None:
    if not isinstance(body, dict) or "company_id" not in body:
        raise bad_request("company_id must be the id of a company, or null")
    return companies.given(t, body["company_id"])


def set_company(state, cid: str, body: Any) -> dict:
    """The owner gives a whole recording to one company, or to none. Shared
    with the web page."""
    with state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        company_id = _company_body(t, body)
        if not companies.may_tag(row):
            raise companies.not_work()
        companies.set_recording(t, cid, company_id)
        return result(t, t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,)))


def set_point_company(state, cid: str | None, point_id: int, body: Any) -> dict:
    """The owner corrects the company of one point. Shared with the web page,
    which knows the point and not the recording."""
    with state.db.tx() as t:
        point = t.one("SELECT * FROM points WHERE id = ?", (point_id,))
        if point is None or (cid is not None and point["client_id"] != cid):
            raise not_found("No such point")
        company_id = _company_body(t, body)
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (point["client_id"],))
        if not companies.may_tag(row):
            raise companies.not_work()
        companies.set_point(t, point, company_id)
        return result(t, row)


@router.put("/recordings/{client_id}/company")
def put_company(client_id: str, request: Request, body: Any = Body(None)):
    return set_company(request.app.state, _client_id(client_id), body)


@router.put("/recordings/{client_id}/points/{point_id}/company")
def put_point_company(client_id: str, point_id: int, request: Request, body: Any = Body(None)):
    return set_point_company(request.app.state, _client_id(client_id), point_id, body)


def set_mode(state, cid: str, mode: str) -> dict:
    """Shared with the web page."""
    with state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        changed = row["mode"] != mode
        if changed and mode == "work" and row["hold"] and row["audio_deleted_ms"] is not None:
            raise ApiError(409, "no_sound", "The sound of this recording was removed, so there is nothing to process")
        if changed and mode == "private":
            purge.make_private(t, cid, process=state.settings.private_processing == "full")
        elif changed:
            purge.make_work(t, cid)
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
    if changed and mode == "private":
        purge.after_purge(state.db, state.backups)
    if changed:
        state.worker.wake()
    return view(row)


@router.patch("/recordings/{client_id}")
def patch_recording(client_id: str, request: Request, body: Any = Body(None)):
    cid = _client_id(client_id)
    if not isinstance(body, dict) or body.get("mode") not in ("work", "private"):
        raise bad_request("mode must be work or private")
    return set_mode(request.app.state, cid, body["mode"])


def delete(state, cid: str) -> bool:
    """Shared with the web page."""
    with state.db.tx() as t:
        found = purge.delete_recording(t, state.audio, cid)
    if found:
        state.worker.cancel(cid)
        purge.after_purge(state.db, state.backups)
    return found


DECISIONS = ("work", "private", "transcribe", "delete")


def decide(state, cid: str, decision: str) -> dict | None:
    """The owner's answer for a recording that waits or was not processed.
    Shared with the web page. Returns None when the recording was deleted."""
    if decision == "delete":
        if not delete(state, cid):
            raise not_found()
        return None
    purged = False
    with state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        if decision in ("work", "transcribe") and row["hold"] and row["audio_deleted_ms"] is not None:
            raise ApiError(409, "no_sound", "The sound of this recording was removed, so there is nothing to process")
        if decision == "work":
            # Said by the owner, so the opening check never runs on it again.
            if row["mode"] != "work":
                purge.make_work(t, cid)
            else:
                t.execute("UPDATE recordings SET hold = NULL, need_check = 0, attempts = 0, next_attempt_ms = NULL "
                          "WHERE client_id = ?", (cid,))
            if row["hold"]:
                t.execute("UPDATE recordings SET error = NULL WHERE client_id = ?", (cid,))
        elif decision == "private":
            if row["mode"] != "private" or row["hold"] in gate.WAITING:
                purge.make_private(t, cid, process=state.settings.private_processing == "full")
                purged = True
        else:
            if row["mode"] != "private":
                raise ApiError(409, "not_private", "Only a Private recording can be transcribed for your eyes only")
            t.execute("UPDATE recordings SET hold = NULL, private_allowed = 1, error = NULL, attempts = 0, "
                      "next_attempt_ms = NULL WHERE client_id = ?", (cid,))
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
    if purged:
        purge.after_purge(state.db, state.backups)
    state.worker.wake()
    return view(row)


@router.post("/recordings/{client_id}/decision")
def post_decision(client_id: str, request: Request, body: Any = Body(None)):
    cid = _client_id(client_id)
    if not isinstance(body, dict) or body.get("decision") not in DECISIONS:
        raise bad_request("decision must be work, private, transcribe or delete")
    result = decide(request.app.state, cid, body["decision"])
    return Response(status_code=204) if result is None else result


@router.delete("/recordings/{client_id}")
def delete_recording(client_id: str, request: Request):
    cid = _client_id(client_id)
    if not delete(request.app.state, cid):
        raise not_found()
    return Response(status_code=204)


@router.post("/forget")
def forget(request: Request, body: Any = Body(None)):
    state = request.app.state
    if not isinstance(body, dict):
        raise bad_request("The body must be a JSON object")
    _, from_ms = _time(body, "from")
    _, to_ms_ = _time(body, "to")
    if to_ms_ <= from_ms:
        raise bad_request("to must be after from")
    if to_ms_ - from_ms > purge.MAX_FORGET_MS:
        raise bad_request("A forget may cover at most 24 hours", "window_too_long")
    with state.db.tx() as t:
        changed, deleted = purge.forget(t, state.audio, from_ms, to_ms_)
    for cid in deleted:
        state.worker.cancel(cid)
    if changed:
        purge.after_purge(state.db, state.backups)
        state.worker.wake()
    return {"recordings_changed": changed}
