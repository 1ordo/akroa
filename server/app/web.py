# SPDX-License-Identifier: LicenseRef-Akroa
"""The owner's web page: list, search, one recording, people, companies,
words, review, and the pairing code for the phone.

Pages are plain HTML made on the server. The buttons call the small JSON
routes under /web/. Both need the session cookie that signing in with the app
token gives. Nothing here loads anything from another site.
"""
from __future__ import annotations

import json
import re
import time
from pathlib import Path
from typing import Any
from urllib.parse import quote

import segno
from fastapi import APIRouter, Body, Depends, Form, Request
from fastapi.responses import HTMLResponse, RedirectResponse, Response
from fastapi.staticfiles import StaticFiles
from fastapi.templating import Jinja2Templates

from . import VERSION, api, auth, companies, gate, hides, mcp, memory, notes, offsite, purge, voices
from .errors import ApiError, bad_request, not_found
from .store import is_client_id
from .text import clock, fold, fts_query, index_text, parse_time
from .voices import speaker_names

HERE = Path(__file__).parent
templates = Jinja2Templates(directory=HERE / "templates")
# The side a line starts on, from its letters and not from its first word. See notes.from_right.
templates.env.filters["side"] = lambda text: "rtl" if notes.from_right(text or "") else "ltr"
# The name people see. It is written here once.
templates.env.globals["brand"] = "Akroa"
router = APIRouter(include_in_schema=False)

HEADERS = {
    "Content-Security-Policy": "default-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; "
                               "frame-ancestors 'none'; form-action 'self'",
    "X-Content-Type-Options": "nosniff",
    # Not "no-referrer": with that, browsers hide the origin of our own forms too.
    "Referrer-Policy": "same-origin",
    "Cache-Control": "no-store",
    "X-Frame-Options": "DENY",
}

MAX_LINE_LENGTH = 4000
# Wrong tokens at the sign-in page, per address they came from. Counting per
# address means a stranger who guesses cannot lock the owner out.
_failed_logins: dict[str, list[float]] = {}
LOGIN_TRIES, LOGIN_WINDOW, LOGIN_SOURCES = 8, 300, 5000


def mount(app) -> None:
    app.mount("/static", StaticFiles(directory=HERE / "static"), name="static")


# --- who is asking -----------------------------------------------------------

class NeedsLogin(Exception):
    pass


_LOCAL_PAGE = re.compile(r"/[A-Za-z0-9/_-]{0,200}")


def safe_next(path: str | None) -> str:
    """Where to go after signing in. Only a plain page on this server: no
    host, no scheme, no query. "//host" would be read as another site."""
    if path and _LOCAL_PAGE.fullmatch(path) and not path.startswith("//") and path != "/login":
        return path
    return "/"


def login_address(request: Request) -> str:
    """The sign-in page, remembering the page that was asked for."""
    wanted = safe_next(request.url.path) if request.method == "GET" else "/"
    return "/login" if wanted == "/" else f"/login?next={wanted}"


def page_session(request: Request) -> None:
    if not auth.has_session(request):
        raise NeedsLogin()


def action_session(request: Request) -> None:
    """For the routes that change something. A page on another site can make
    a browser send our cookie, but it cannot set this header or fake Origin."""
    if not auth.has_session(request):
        raise ApiError(401, "unauthorized", "Sign in first")
    if not auth.same_origin(request) or request.headers.get("x-requested-with") != "akroa":
        raise ApiError(403, "forbidden", "This request did not come from the page")


def is_https(request: Request) -> bool:
    return request.url.scheme == "https" or request.headers.get("x-forwarded-proto") == "https"


# --- showing things ----------------------------------------------------------

def when(iso: str) -> dict:
    """A recording's start, in the clock of the device that made it."""
    try:
        d = parse_time(iso)
    except ValueError:
        return {"day": "", "time": "", "key": ""}
    return {"day": d.strftime("%A %-d %B %Y"), "time": d.strftime("%H:%M"), "key": d.strftime("%Y-%m-%d")}


def length(row) -> str:
    return clock(max(0, row["ended_ms"] - row["started_ms"]))


def counts(t) -> dict:
    """The number in the menu: everything waiting for a yes or a no."""
    return {
        "review": t.value("SELECT COUNT(*) FROM facts f WHERE f.status = 'review' AND NOT EXISTS "
                          "(SELECT 1 FROM segments x WHERE x.id = f.segment_id AND x.hidden = 1)")
        + t.value("SELECT COUNT(*) FROM people WHERE status = 'proposed'")
        + t.value("SELECT COUNT(*) FROM words WHERE status = 'proposed'"),
    }


def firms(t) -> list[dict]:
    """The owner's companies, by name, for every list that offers them."""
    return [{"id": r["id"], "name": r["name"]} for r in t.all("SELECT id, name FROM companies ORDER BY name COLLATE NOCASE")]


def chosen(t, value: str | None) -> int | None:
    """The company a page was asked to show, or None for all of them."""
    if value and value.isdigit() and t.one("SELECT 1 FROM companies WHERE id = ?", (int(value),)):
        return int(value)
    return None


def page(request: Request, name: str, t=None, status: int = 200, **context) -> HTMLResponse:
    if t is not None:
        context["counts"] = counts(t)
        context["firms"] = firms(t)
    else:
        with request.app.state.db.tx() as tx:
            context["counts"] = counts(tx)
            context["firms"] = firms(tx)
    context.setdefault("active", "")
    context["version"] = VERSION
    response = templates.TemplateResponse(request, name, context, status_code=status)
    response.headers.update(HEADERS)
    return response


def plain(request: Request, name: str, status: int = 200, **context) -> HTMLResponse:
    """A page for someone who is not signed in. It shows nothing the server holds."""
    context["version"] = VERSION
    response = templates.TemplateResponse(request, name, context, status_code=status)
    response.headers.update(HEADERS)
    return response


def not_found_page(request: Request) -> Response:
    if not auth.has_session(request):
        return RedirectResponse(login_address(request), status_code=303)
    with request.app.state.db.tx() as t:
        return page(request, "recordings.html", t, status=404, active="home", missing=True, **listing(t, "", "all"))


def card(t, row) -> dict:
    w = when(row["started_at"])
    return {
        "companies": companies.of_recording(t, row),
        "id": row["client_id"], "title": row["title"], "mode": row["mode"], "status": gate.shown(row),
        "reason": gate.reason(row),
        "error": row["error"], "source": row["source"], "day": w["day"], "time": w["time"], "day_key": w["key"],
        "length": length(row), "apps": [a["name"] for a in json.loads(row["apps"] or "[]")],
        "speakers": voices.count(t, row["client_id"]),
        "points": t.value("SELECT COUNT(*) FROM points WHERE client_id = ?", (row["client_id"],)),
    }


def voice_view(v: dict, i: int) -> dict:
    """One voice of a recording, as its row on the page needs it.

    `state` is what the row offers: plain (a name to type), named (the owner
    typed one), linked (the owner said who it is), voice (a remembered voice
    named it), guess (a question to answer)."""
    if v["guess"]:
        state = "guess"
    elif v["match"] == "voice":
        state = "voice"
    elif v["person_id"] is not None:
        state = "linked"
    else:
        state = "named" if v["typed"] else "plain"
    return {"label": v["label"], "labels": " ".join(v["labels"]), "name": v["name"], "tone": i % 6, "state": state,
            "me": v["me"], "person_id": v["person_id"], "guess": v["guess"], "remembered": v["remembered"]}


def sample_view(s: dict) -> dict:
    return s | {"day": when(s["started_at"])["day"], "where": "microphone" if s["track"] == "mic" else "call audio",
                "length": f'{s["seconds"]} s' if s["seconds"] < 90 else f'{round(s["seconds"] / 60)} min'}


def fact_view(f) -> dict:
    return {"id": f["id"], "kind": f["kind"], "text": f["text"], "rec": f["client_id"], "line": f["idx"] + 1,
            "title": f["title"], "said": f["said"], "company": f["company"]}


_FACT = ("SELECT f.id, f.kind, f.text, f.status, f.reason, f.client_id, s.idx, s.text AS said, r.title, p.name AS person, "
         "c.name AS company "
         "FROM facts f JOIN segments s ON s.id = f.segment_id AND s.hidden = 0 JOIN recordings r ON r.client_id = f.client_id "
         "LEFT JOIN people p ON p.id = f.person_id LEFT JOIN companies c ON c.id = f.company_id ")


# --- signing in --------------------------------------------------------------

@router.get("/login")
def login_page(request: Request, next: str = ""):
    if auth.has_session(request):
        return RedirectResponse(safe_next(next), status_code=303)
    return plain(request, "login.html", error=None, next=safe_next(next))


@router.post("/login")
def login(request: Request, token: str = Form(""), next: str = Form("")):
    now, source = time.monotonic(), auth.source_address(request)
    for key in [k for k, tries in _failed_logins.items() if now - tries[-1] >= LOGIN_WINDOW]:
        del _failed_logins[key]
    failed = [t for t in _failed_logins.get(source, []) if now - t < LOGIN_WINDOW]
    error, status = None, 200
    if not auth.same_origin(request):
        error, status = "This form was not sent from this page.", 403
    elif len(failed) >= LOGIN_TRIES:
        error, status = "Too many tries. Wait five minutes.", 429
    elif not auth.same(token.strip(), request.app.state.settings.app_token):
        if source in _failed_logins or len(_failed_logins) < LOGIN_SOURCES:
            _failed_logins[source] = failed + [now]
        error, status = "That is not the app token.", 401
    if error:
        return plain(request, "login.html", status=status, error=error, next=safe_next(next))
    session_id = auth.open_session(request.app.state.db)
    response = RedirectResponse(safe_next(next), status_code=303)
    response.set_cookie(auth.COOKIE, session_id, max_age=auth.SESSION_DAYS * 24 * 3600, httponly=True,
                        samesite="strict", secure=is_https(request), path="/")
    return response


@router.post("/logout")
def logout(request: Request):
    if auth.same_origin(request):
        auth.close_session(request.app.state.db, request.cookies.get(auth.COOKIE))
    response = RedirectResponse("/login", status_code=303)
    response.delete_cookie(auth.COOKIE, path="/")
    return response


# --- pages -------------------------------------------------------------------

@router.get("/", dependencies=[Depends(page_session)])
def home(request: Request, show: str = "all", company: str = ""):
    return _home(request, "", show, company)


@router.post("/search", dependencies=[Depends(page_session)])
def search(request: Request, q: str = Form(""), show: str = Form("all"), company: str = Form("")):
    """The words searched for travel in the body, never in the address: an
    address ends up in browser history and in the log of any proxy in front."""
    if not auth.same_origin(request):
        raise ApiError(403, "forbidden", "This request did not come from the page")
    return _home(request, q, show, company)


def listing(t, q: str, show: str, company: str = "") -> dict:
    """What the list beside every recording shows: the days, or what a search
    found. With a company, only the recordings that cover it."""
    show = show if show in ("all", "work", "private") else "all"
    q = q.strip()[:200]
    where, args = ("r.mode = ?", [show]) if show != "all" else ("1=1", [])
    firm = chosen(t, company)
    if firm is not None:
        where, args = f"{where} AND {companies.TAGGED.format(c='?')}", args + [firm, firm]
    hits, query = [], fts_query(q) if q else None
    if q:
        if query:
            rows = t.all(
                "SELECT s.client_id, s.idx, s.speaker, s.text, s.start_ms, r.title, r.started_at, r.mode "
                "FROM lines_fts JOIN segments s ON s.id = lines_fts.rowid AND s.hidden = 0 JOIN recordings r ON r.client_id = s.client_id "
                f"WHERE lines_fts MATCH ? AND {where} ORDER BY r.started_ms DESC, s.idx LIMIT 80", (query, *args))
            names: dict[str, dict] = {}
            for r in rows:
                who = names.setdefault(r["client_id"], speaker_names(t, r["client_id"]))
                w = when(r["started_at"])
                hits.append({"id": r["client_id"], "line": r["idx"] + 1, "at": clock(r["start_ms"]),
                             "speaker": who.get(r["speaker"], "Speaker"), "text": r["text"], "title": r["title"],
                             "day": w["day"], "time": w["time"], "mode": r["mode"]})
        like = "%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        rows = t.all(f"SELECT * FROM recordings r WHERE {where} AND r.title LIKE ? ESCAPE '\\' "
                     "ORDER BY r.started_ms DESC LIMIT 20", (*args, like))
    else:
        rows = t.all(f"SELECT * FROM recordings r WHERE {where} ORDER BY r.started_ms DESC LIMIT 300", tuple(args))
    days: list[dict] = []
    for c in (card(t, r) for r in rows):
        if not days or days[-1]["key"] != c["day_key"]:
            days.append({"key": c["day_key"], "day": c["day"], "cards": []})
        days[-1]["cards"].append(c)
    return {"q": q, "show": show, "firm": firm, "days": days, "hits": hits,
            "total": t.value("SELECT COUNT(*) FROM recordings")}


def _home(request: Request, q: str, show: str, company: str = ""):
    with request.app.state.db.tx() as t:
        return page(request, "recordings.html", t, active="home", **listing(t, q, show, company))


@router.get("/recordings/{client_id}", dependencies=[Depends(page_session)])
def recording_page(client_id: str, request: Request):
    cid = client_id.lower()
    if not is_client_id(cid):
        return not_found_page(request)
    with request.app.state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            return page(request, "recordings.html", t, status=404, active="home", missing=True, **listing(t, "", "all"))
        heard = voices.listing(t, cid, row)
        names = {label: v["name"] for v in heard for label in v["labels"]}
        tones = {label: i % 6 for i, v in enumerate(heard) for label in v["labels"]}
        segments = t.all("SELECT * FROM segments WHERE client_id = ? ORDER BY idx", (cid,))
        number = {s["id"]: s["idx"] + 1 for s in segments}
        lines = [{"id": s["id"], "n": s["idx"] + 1, "at": clock(s["start_ms"]), "label": s["speaker"],
                  "speaker": names.get(s["speaker"], "Speaker"),
                  "tone": tones.get(s["speaker"], 0), "start_ms": s["start_ms"], "end_ms": s["end_ms"],
                  "text": s["text"], "edited": s["original"] is not None, "failed": bool(s["failed"]),
                  "hidden": bool(s["hidden"]), "cut": None, "cut_head": None} for s in segments]
        # Parts that were cut. Their lines stay on the page, folded away under one row each.
        length_ms = max(0, row["ended_ms"] - row["started_ms"])
        share = lambda ms: round(100 * min(max(ms, 0), length_ms) / length_ms, 3) if length_ms else 0   # noqa: E731
        cuts = [c | {"from": clock(c["start_ms"]), "to": clock(c["end_ms"]), "span": clock(c["end_ms"] - c["start_ms"]),
                     "left": share(c["start_ms"]), "width": round(max(.4, share(c["end_ms"]) - share(c["start_ms"])), 3)}
                for c in hides.listing(t, cid)]
        headed = set()
        for line in lines:
            if not line["hidden"]:
                continue
            middle = (line["start_ms"] + line["end_ms"]) // 2
            cut = next((c for c in cuts if c["start_ms"] <= middle < c["end_ms"]), None)
            if cut is not None:
                line["cut"] = cut["id"]
                if cut["id"] not in headed:
                    headed.add(cut["id"])
                    line["cut_head"] = cut
        # How it reads: a voice is named once for all it says in a row, a short answer
        # takes one small row, and a long silence is said.
        before = None
        for i, line in enumerate(lines):
            line["cont"] = line["brief"] = False
            line["pause"] = None
            if line["hidden"]:
                before = None                    # after a cut part the voice is named again
                continue
            if before is not None:
                quiet = line["start_ms"] - before["end_ms"]
                if quiet >= LONG_PAUSE_MS:
                    line["pause"] = f"{quiet // 60000} min of silence"
                elif line["label"] == before["label"] and not line["failed"] and not before["failed"]:
                    line["cont"] = True
            after = next((x for x in lines[i + 1:i + 2] if not x["hidden"]), None)
            alone = not line["cont"] and not (after and after["label"] == line["label"]
                                              and after["start_ms"] - line["end_ms"] < LONG_PAUSE_MS)
            line["brief"] = (alone and not line["failed"] and not line["edited"]
                             and len(line["text"]) <= BRIEF_CHARS and len(line["text"].split()) <= BRIEF_WORDS)
            before = line
        # How much of the talking each voice did.
        spoke: dict[str, int] = {}
        for line in lines:
            if not line["hidden"] and not line["failed"]:
                spoke[line["label"]] = spoke.get(line["label"], 0) + max(0, line["end_ms"] - line["start_ms"])
        total = sum(spoke.values())

        def share_of(voice: dict) -> int | None:
            ms = sum(spoke.get(label, 0) for label in voice["labels"])
            return round(100 * ms / total) if total and len(heard) > 1 else None

        # The strip under the title: who spoke when, as one bar.
        bars = []
        for line in lines:
            if line["hidden"] or line["failed"]:
                continue
            last = bars[-1] if bars else None
            if last and last["tone"] == line["tone"] and line["start_ms"] - last["end"] < 1500:
                last["end"] = max(last["end"], line["end_ms"])
            else:
                bars.append({"tone": line["tone"], "start": line["start_ms"], "end": line["end_ms"]})
        bars = [{"tone": b["tone"], "left": share(b["start"]), "width": round(max(.15, share(b["end"]) - share(b["start"])), 3)}
                for b in bars]
        tagged = companies.may_tag(row)
        known = companies.names(t) if tagged else {}
        points = [{"id": p["id"], "text": p["text"], "lines": [number[i] for i in json.loads(p["lines"]) if i in number],
                   "company_id": p["company_id"] if p["company_id"] in known else None,
                   "company": known.get(p["company_id"]), "manual": tagged and bool(p["company_manual"])}
                  for p in t.all("SELECT * FROM points WHERE client_id = ? ORDER BY idx", (cid,))]
        facts = [{"id": f["id"], "kind": f["kind"], "text": f["text"], "status": f["status"], "person": f["person"],
                  "company": f["company"],
                  "line": f["idx"] + 1} for f in t.all(_FACT + "WHERE f.client_id = ? ORDER BY f.id", (cid,))]
        first = t.one("SELECT cuts FROM tracks WHERE client_id = ? ORDER BY name DESC LIMIT 1", (cid,))
        forgotten = sum(span for _, span in json.loads(first["cuts"])) if first else 0
        rec = card(t, row) | {
            "keep_audio": bool(row["keep_audio"]), "audio_gone": row["audio_deleted_ms"] is not None,
            "forgotten": clock(forgotten) if forgotten else None,
            "speaker_list": [voice_view(v, i) | {"share": share_of(v)} for i, v in enumerate(heard)],
            "has_me": any(v["me"] for v in heard),
            # A voice can be remembered from a Work recording that nothing holds, while its sound is there.
            "can_remember": (voices.allowed(row) and row["audio_deleted_ms"] is None
                             and request.app.state.settings.voices),
            # Whether this recording can belong to a company, the one its owner gave all of it to,
            # and what was taught since its points were made.
            "tagged": tagged, "company_id": row["company_id"] if tagged and row["company_manual"] else None,
            "company_all": tagged and bool(row["company_manual"]),
            "taught": companies.taught_since(t, row),
            # For cutting parts out and running it again.
            "length_ms": length_ms, "points_stale": bool(row["points_stale"]) and row["status"] == "done",
            "fixed": sum(1 for line in lines if line["edited"]),
            "language": row["language"] or "auto", "speaker_counts": json.loads(row["speaker_counts"] or "{}"),
            "tracks": [{"name": tr["name"], "label": TRACK_LABELS[(row["source"] == "call", tr["name"])]}
                       for tr in t.all("SELECT name FROM tracks WHERE client_id = ? AND received = 1 ORDER BY name DESC", (cid,))],
        }
        return page(request, "recordings.html", t, active="home", rec=rec, lines=lines, points=points, facts=facts,
                    cuts=cuts, bars=bars, languages=api.LANGUAGES, max_speakers=api.MAX_SPEAKERS,
                    audio_days=request.app.state.settings.audio_days,
                    private_kept_only=request.app.state.settings.private_processing == "off", **listing(t, "", "all"))


# A silence this long between two lines is said on the page.
LONG_PAUSE_MS = 120_000
# A line this short, from a voice that says nothing before or after it, takes one small row.
BRIEF_CHARS = 24
BRIEF_WORDS = 3

# What the choice "how many people" is called for a track, on a call and off one.
TRACK_LABELS = {(True, "mic"): "People in the room", (True, "app"): "People on the call",
                (False, "mic"): "People", (False, "app"): "People"}


# --- taking the notes out ----------------------------------------------------

def notes_of(t, row) -> dict:
    """What the notes of one recording hold, with the names its page shows."""
    cid = row["client_id"]
    names = {label: v["name"] for v in voices.listing(t, cid, row) for label in v["labels"]}
    tagged = companies.may_tag(row)
    known = companies.names(t) if tagged else {}
    w = when(row["started_at"])
    return {
        "title": row["title"] or "Untitled recording", "day": w["day"], "time": w["time"], "day_key": w["key"],
        "length": length(row),
        "company": known.get(row["company_id"]) if tagged and row["company_manual"] else None,
        "points": [{"text": p["text"], "company": known.get(p["company_id"])}
                   for p in t.all("SELECT text, company_id FROM points WHERE client_id = ? ORDER BY idx", (cid,))],
        "span": notes.span(row["ended_ms"] - row["started_ms"]),
        "lines": [{"at": clock(s["start_ms"]), "ms": s["start_ms"], "speaker": names.get(s["speaker"], "Speaker"),
                   "text": s["text"], "failed": bool(s["failed"])}
                  for s in t.all("SELECT * FROM segments WHERE client_id = ? AND hidden = 0 ORDER BY idx", (cid,))],
    }


def _notes(request: Request, client_id: str) -> dict | None:
    cid = client_id.lower()
    if not is_client_id(cid):
        return None
    with request.app.state.db.tx() as t:
        row = t.one("SELECT * FROM recordings WHERE client_id = ?", (cid,))
        return notes_of(t, row) if row is not None else None


def _notes_file(request: Request, client_id: str, transcript: str, kind: str, markdown: bool, keep: bool) -> Response:
    n = _notes(request, client_id)
    if n is None:
        return Response("Not found\n", status_code=404, media_type="text/plain; charset=utf-8", headers=HEADERS)
    headers = HEADERS | ({"Content-Disposition": notes.file_name(n, "md")} if keep else {})
    return Response(notes.as_text(n, transcript == "1", markdown), media_type=f"{kind}; charset=utf-8", headers=headers)


@router.get("/recordings/{client_id}/notes.txt", dependencies=[Depends(page_session)])
def notes_text(client_id: str, request: Request, transcript: str = ""):
    """For Copy and Share on the recording's page."""
    return _notes_file(request, client_id, transcript, "text/plain", markdown=False, keep=False)


@router.get("/recordings/{client_id}/notes.md", dependencies=[Depends(page_session)])
def notes_markdown(client_id: str, request: Request, transcript: str = ""):
    """A file to keep."""
    return _notes_file(request, client_id, transcript, "text/markdown", markdown=True, keep=True)


@router.get("/recordings/{client_id}/notes", dependencies=[Depends(page_session)])
def notes_page(client_id: str, request: Request, transcript: str = ""):
    """The notes alone on white paper. The browser prints it, or saves it as a PDF."""
    n = _notes(request, client_id)
    if n is None:
        return not_found_page(request)
    response = templates.TemplateResponse(request, "notes.html", {
        "n": n, "transcript": transcript == "1", "failed": notes.FAILED, "version": VERSION,
        "lines": notes.turns(n["lines"]), "heard": notes.heard(n["lines"])})
    response.headers.update(HEADERS)
    return response


@router.get("/people", dependencies=[Depends(page_session)])
def people_page(request: Request, company: str = ""):
    """With a company, only the facts that belong to it, and the people those
    facts are about."""
    with request.app.state.db.tx() as t:
        firm = chosen(t, company)
        only, args = ("AND f.company_id = ? ", (firm,)) if firm is not None else ("", ())
        people = []
        for p in t.all("SELECT * FROM people WHERE status = 'approved' ORDER BY name COLLATE NOCASE"):
            facts = t.all(_FACT + f"WHERE f.person_id = ? AND f.status = 'kept' {only}ORDER BY r.started_ms DESC",
                          (p["id"], *args))
            if firm is not None and not facts:
                continue
            people.append({"id": p["id"], "name": p["name"], "role": p["role"], "note": p["note"],
                           "me": bool(p["is_me"]), "voice": [sample_view(s) for s in voices.samples_of(t, p["id"])],
                           "facts": [fact_view(f) for f in facts]})
        general = [fact_view(f) for f in t.all(
            _FACT + f"WHERE f.person_id IS NULL AND f.status = 'kept' {only}ORDER BY r.started_ms DESC LIMIT 300", args)]
        return page(request, "people.html", t, active="people", people=people, general=general, firm=firm)


@router.get("/companies", dependencies=[Depends(page_session)])
def companies_page(request: Request):
    with request.app.state.db.tx() as t:
        return page(request, "companies.html", t, active="companies", companies=companies.listing(t))


@router.get("/words", dependencies=[Depends(page_session)])
def words_page(request: Request, company: str = ""):
    """`company` is a company's id, or "none" for the words that belong to all."""
    with request.app.state.db.tx() as t:
        firm = chosen(t, company)
        only, args = "", ()
        if firm is not None:
            only, args = "AND w.company_id = ?", (firm,)
        elif company == "none":
            only = "AND w.company_id IS NULL"
        words = [dict(w) for w in t.all(
            "SELECT w.id, w.word, w.meaning, w.company_id, c.name AS company FROM words w "
            f"LEFT JOIN companies c ON c.id = w.company_id WHERE w.status = 'active' {only} ORDER BY w.word COLLATE NOCASE", args)]
        return page(request, "words.html", t, active="words", words=words, firm=firm,
                    shared=firm is None and company == "none",
                    total=t.value("SELECT COUNT(*) FROM words WHERE status = 'active'"))


@router.get("/review", dependencies=[Depends(page_session)])
def review_page(request: Request):
    with request.app.state.db.tx() as t:
        people = []
        for p in t.all("SELECT * FROM people WHERE status = 'proposed' ORDER BY id"):
            # A yes on the person keeps only the facts that waited for that yes.
            # A fact in review is answered on its own, so it is not listed here.
            facts = t.all(_FACT + "WHERE f.person_id = ? AND f.status = 'held' ORDER BY f.id", (p["id"],))
            checking = t.one("SELECT COUNT(*) AS n FROM facts f WHERE f.person_id = ? AND f.status = 'review' "
                             "AND NOT EXISTS (SELECT 1 FROM segments x WHERE x.id = f.segment_id AND x.hidden = 1)", (p["id"],))["n"]
            people.append({"id": p["id"], "name": p["name"], "role": p["role"], "checking": checking,
                           "facts": [fact_view(f) for f in facts]})
        facts = [fact_view(f) | {"reason": f["reason"], "person": f["person"]}
                 for f in t.all(_FACT + "WHERE f.status = 'review' ORDER BY f.id")]
        words = [dict(w) for w in t.all(
            "SELECT w.id, w.word, w.origin_client_id AS rec, r.title FROM words w "
            "LEFT JOIN recordings r ON r.client_id = w.origin_client_id WHERE w.status = 'proposed' ORDER BY w.id")]
        return page(request, "review.html", t, active="review", people=people, facts=facts, words=words)


@router.get("/pair", dependencies=[Depends(page_session)])
def pair_page(request: Request):
    return page(request, "pair.html", active="pair", url=public_url(request))


MASK = "\u2022" * 8

# One line for each route of the API, shown on the Connect page. A test keeps
# this in step with the routes the server really has.
API_ROUTES = {
    ("GET", "/api/v1/health"): "Says the server is up and which API version it speaks.",
    ("POST", "/api/v1/recordings"): "Announces a recording and its tracks before any sound is sent.",
    ("GET", "/api/v1/recordings"): "Every recording on the server, newest first, a page at a time.",
    ("POST", "/api/v1/search"): "Recordings by a word in the title, and lines by what was said.",
    ("PUT", "/api/v1/recordings/{client_id}/tracks/{name}"): "Sends the sound of one track. A broken upload can be sent again.",
    ("POST", "/api/v1/recordings/{client_id}/complete"): "Says every track is sent, so the work on it starts.",
    ("GET", "/api/v1/recordings/{client_id}"): "Where a recording stands: received, being worked on, done, or waiting for you.",
    ("GET", "/api/v1/recordings/{client_id}/result"): "The transcript, the points, the companies and the voices of one recording.",
    ("PATCH", "/api/v1/recordings/{client_id}"): "Turns a recording to Work or to Private.",
    ("POST", "/api/v1/recordings/{client_id}/decision"): "Your answer when the server asks about a recording: work, private, transcribe or delete.",
    ("DELETE", "/api/v1/recordings/{client_id}"): "Deletes a recording with its sound, words, points and facts.",
    ("PUT", "/api/v1/recordings/{client_id}/speakers/{label}"): "Names a voice, remembers it, or answers the server's guess.",
    ("POST", "/api/v1/recordings/{client_id}/cuts"): "Cuts a part out of a recording. The sound is kept, and the cut can be taken back.",
    ("DELETE", "/api/v1/recordings/{client_id}/cuts/{cut_id}"): "Takes a cut back.",
    ("POST", "/api/v1/recordings/{client_id}/again"): "Runs the transcript, the speakers or the points of a recording again.",
    ("PUT", "/api/v1/recordings/{client_id}/company"): "Gives a whole recording to one company, or to none.",
    ("PUT", "/api/v1/recordings/{client_id}/points/{point_id}/company"): "Gives one point to a company, or to none.",
    ("GET", "/api/v1/people"): "The people you approved, for naming a voice.",
    ("GET", "/api/v1/companies"): "Your companies.",
    ("POST", "/api/v1/forget"): "Forgets a stretch of time in every recording that covers it.",
}


def connect_codes(url: str, mcp_token: str, app_token: str) -> dict:
    """The commands on the Connect page. The page is drawn with dots for the
    tokens. The real ones are made only when the owner asks."""
    name = templates.env.globals["brand"].lower()
    desktop = {"mcpServers": {name: {
        "command": "npx",
        "args": ["-y", "mcp-remote", f"{url}/mcp/", "--header", "Authorization:${AKROA_AUTH}"],
        "env": {"AKROA_AUTH": f"Bearer {mcp_token}"}}}}
    return {
        "name": name,
        "claude_code": f'claude mcp add --transport http --scope user {name} {url}/mcp/ '
                       f'--header "Authorization: Bearer {mcp_token}"',
        "desktop": json.dumps(desktop, indent=2, ensure_ascii=False),
        "curl": f'curl -H "Authorization: Bearer {app_token}" {url}/api/v1/companies',
    }


@router.get("/connect", dependencies=[Depends(page_session)])
def connect_page(request: Request):
    url = public_url(request)
    tools = [{"name": t["name"], "what": t["description"]} for t in mcp.TOOLS]
    routes = [{"method": m, "path": p.removeprefix("/api/v1"), "what": what} for (m, p), what in API_ROUTES.items()]
    storage = request.app.state.mirror.public()
    return page(request, "connect.html", active="connect", url=url, tools=tools, routes=routes,
                codes=connect_codes(url, MASK, MASK), storage=storage, storage_checked=ago(storage),
                audio_days=request.app.state.settings.audio_days)


def ago(storage: dict) -> str:
    last = storage.get("last") or {}
    minutes = int(time.time() - last.get("at", time.time())) // 60
    if minutes < 1:
        return "just now"
    if minutes < 60:
        return f"{minutes} {'minute' if minutes == 1 else 'minutes'} ago"
    return f"{minutes // 60} {'hour' if minutes < 120 else 'hours'} ago"


def public_url(request: Request) -> str:
    settings = request.app.state.settings
    if settings.public_url:
        return settings.public_url
    scheme = "https" if is_https(request) else request.url.scheme
    host = request.headers.get("x-forwarded-host") or request.headers.get("host") or request.url.netloc
    return f"{scheme}://{host}"


# --- actions -----------------------------------------------------------------

actions = APIRouter(prefix="/web", dependencies=[Depends(action_session)], include_in_schema=False)


def _cid(value: str) -> str:
    value = value.lower()
    if not is_client_id(value):
        raise not_found()
    return value


def _text(body: Any, key: str, limit: int, allow_empty: bool = False) -> str:
    value = body.get(key, "" if allow_empty else None) if isinstance(body, dict) else None
    if not isinstance(value, str):
        raise bad_request(f"{key} must be text")
    value = " ".join(value.split())
    if (not value and not allow_empty) or len(value) > limit:
        raise bad_request(f"{key} must be 1 to {limit} characters")
    return value


@actions.post("/pair-code")
def pair_code(request: Request):
    """The pairing code holds the app token, so it is only made when asked
    for, never as part of a page that could be left open."""
    url = public_url(request)
    token = request.app.state.settings.app_token
    payload = json.dumps({"url": url, "token": token}, separators=(",", ":"))
    # Always black on white, whatever the theme, so every scanner reads it.
    svg = segno.make(payload, error="m").svg_inline(scale=5, border=2, omitsize=True)
    link = f"akroa://pair?url={quote(url, safe='')}&token={quote(token, safe='')}"
    return {"svg": svg, "link": link, "url": url}


@actions.post("/connect-codes")
def connect_codes_action(request: Request, body: Any = Body(None)):
    """The commands with their token, for one part of the Connect page. Made
    only when asked for, like the pairing code. The Claude part carries the
    read-only token and never the app token."""
    settings = request.app.state.settings
    which = body.get("for") if isinstance(body, dict) else None
    codes = connect_codes(public_url(request), settings.mcp_token, settings.app_token)
    if which == "claude":
        return {"codes": {k: codes[k] for k in ("claude_code", "desktop")}}
    if which == "api":
        return {"codes": {"curl": codes["curl"]}}
    raise bad_request("for must be claude or api")


@actions.post("/storage")
def storage_link(request: Request, body: Any = Body(None)):
    """Links a bucket. The key is tried first: it must write, list and remove
    in the folder. Nothing is saved when it cannot."""
    mirror = request.app.state.mirror
    if not isinstance(body, dict):
        raise bad_request("The form is empty")
    try:
        mirror.link(body)
    except ValueError as e:
        raise bad_request(str(e)) from None
    except offsite.StorageError as e:
        raise ApiError(502, "storage_refused", str(e)) from None
    # A bucket with nothing in it protects nothing: a server that has no copy
    # of its database yet makes one now. Making it starts the first copy.
    backups = request.app.state.backups
    if backups.list():
        mirror.request()
    else:
        backups.nightly()
    return {"storage": mirror.public()}


@actions.post("/storage/sync")
def storage_sync(request: Request):
    mirror = request.app.state.mirror
    result = mirror.sync()
    if result is None:
        raise ApiError(409, "not_linked", "No bucket is linked")
    if not result["ok"]:
        raise ApiError(502, "storage_refused", result["error"])
    return {"storage": mirror.public()}


@actions.post("/storage/unlink")
def storage_unlink(request: Request, body: Any = Body(None)):
    """Ends the link. `remove` empties the folder in the bucket first."""
    remove = isinstance(body, dict) and body.get("remove") is True
    try:
        removed = request.app.state.mirror.unlink(remove)
    except offsite.StorageError as e:
        raise ApiError(502, "storage_refused", f"{e}. The link was kept, so you can try again.") from None
    return {"removed": removed}


@actions.post("/recordings/{client_id}/mode")
def set_mode(client_id: str, request: Request, body: Any = Body(None)):
    if not isinstance(body, dict) or body.get("mode") not in ("work", "private"):
        raise bad_request("mode must be work or private")
    return api.set_mode(request.app.state, _cid(client_id), body["mode"])


@actions.post("/recordings/{client_id}/decision")
def decide(client_id: str, request: Request, body: Any = Body(None)):
    """The answer for a recording that waits or was not processed."""
    if not isinstance(body, dict) or body.get("decision") not in api.DECISIONS:
        raise bad_request("decision must be work, private, transcribe or delete")
    result = api.decide(request.app.state, _cid(client_id), body["decision"])
    return {"deleted": True} if result is None else result


@actions.post("/recordings/{client_id}/keep")
def set_keep(client_id: str, request: Request, body: Any = Body(None)):
    if not isinstance(body, dict) or not isinstance(body.get("keep"), bool):
        raise bad_request("keep must be true or false")
    with request.app.state.db.tx() as t:
        cur = t.execute("UPDATE recordings SET keep_audio = ? WHERE client_id = ?", (1 if body["keep"] else 0, _cid(client_id)))
        if cur.rowcount == 0:
            raise not_found()
    return {"keep": body["keep"]}


@actions.post("/recordings/{client_id}/title")
def set_title(client_id: str, request: Request, body: Any = Body(None)):
    title = _text(body, "title", 120)
    with request.app.state.db.tx() as t:
        if t.execute("UPDATE recordings SET title = ? WHERE client_id = ?", (title, _cid(client_id))).rowcount == 0:
            raise not_found()
    return {"title": title}


@actions.post("/recordings/{client_id}/delete")
def delete_recording(client_id: str, request: Request):
    if not api.delete(request.app.state, _cid(client_id)):
        raise not_found()
    return {"deleted": True}


@actions.post("/recordings/{client_id}/redo")
def redo(client_id: str, request: Request):
    """Makes the points again. A failed recording is heard again from the
    start. Memory is left as the owner has it: making it again would bring
    back facts they removed. It is only made here if it never succeeded."""
    cid = _cid(client_id)
    state = request.app.state
    with state.db.tx() as t:
        row = t.one("SELECT status FROM recordings WHERE client_id = ?", (cid,))
        if row is None:
            raise not_found()
        if row["status"] not in ("done", "failed"):
            raise ApiError(409, "busy", "This recording is still being worked on")
        t.execute(
            "UPDATE recordings SET status = 'queued', error = NULL, attempts = 0, next_attempt_ms = NULL, "
            "need_points = 1, generation = generation + 1 WHERE client_id = ?", (cid,))
    state.worker.wake()
    return {"status": "queued"}


@actions.post("/recordings/{client_id}/again")
def run_again(client_id: str, request: Request, body: Any = Body(None)):
    """The transcript, the speakers or the points again, as the owner chose."""
    return {"status": api.again(request.app.state, _cid(client_id), body)["status"]}


@actions.post("/recordings/{client_id}/cuts")
def cut_part(client_id: str, request: Request, body: Any = Body(None)):
    """Cuts a stretch out of a recording. The sound is not touched."""
    cid = _cid(client_id)
    api.set_cut(request.app.state, cid, body)
    with request.app.state.db.tx() as t:
        return {"cuts": hides.listing(t, cid)}


@actions.post("/recordings/{client_id}/cuts/{cut_id}/restore")
def restore_part(client_id: str, cut_id: int, request: Request):
    cid = _cid(client_id)
    api.set_cut(request.app.state, cid, cut_id=cut_id)
    with request.app.state.db.tx() as t:
        return {"cuts": hides.listing(t, cid)}


@actions.post("/recordings/{client_id}/speakers")
async def name_speaker(client_id: str, request: Request, body: Any = Body(None)):
    """One change to one voice in one recording. The body names the voice by
    `label` and carries the same change the app route takes.

    A typed name is a label on this recording only: it adds nobody to memory
    and is not matched to any other recording. A voice is remembered only
    when the body says `remember`, which the page sends after its owner
    pressed Remember and said yes."""
    cid = _cid(client_id)
    label = body.get("label") if isinstance(body, dict) else None
    if not isinstance(label, str):
        raise not_found("No such speaker")
    change = {k: v for k, v in body.items() if k != "label"}
    if set(change) == {"name"}:
        change["name"] = _text(body, "name", 60, allow_empty=True)
    done = await api.set_speaker(request.app.state, cid, label, change)
    with request.app.state.db.tx() as t:
        mine = next((v for v in voices.listing(t, cid) if label in v["labels"]), None)
    if mine is None:
        raise not_found("No such speaker")
    return {"label": mine["label"], "labels": mine["labels"], "name": mine["name"], "person_id": mine["person_id"],
            "remembered": done["remembered"], "sample_removed": done["sample_removed"]}


@actions.post("/voices/{sample_id}/remove")
def remove_voice_sample(sample_id: int, request: Request):
    """Removes one remembered sample of a voice."""
    with request.app.state.db.tx() as t:
        if not voices.remove_sample(t, sample_id):
            raise not_found("No such voice sample")
    _scrub(request)
    return {"removed": True}


@actions.post("/people/{person_id}/forget-voice")
def forget_voice(person_id: int, request: Request):
    """Removes everything remembered about one person's voice. The person
    and the facts about them stay."""
    with request.app.state.db.tx() as t:
        if not voices.forget_voice(t, person_id):
            raise not_found("No such person")
    _scrub(request)
    return {"forgotten": True}


@actions.post("/lines/{line_id}")
def fix_line(line_id: int, request: Request, body: Any = Body(None)):
    text = _text(body, "text", MAX_LINE_LENGTH)
    with request.app.state.db.tx() as t:
        row = t.one("SELECT * FROM segments WHERE id = ?", (line_id,))
        if row is None:
            raise not_found("No such line")
        if text == row["text"]:
            return {"text": text, "edited": row["original"] is not None, "words": 0}
        t.execute("UPDATE segments SET text = ?, original = COALESCE(original, ?), failed = 0 WHERE id = ?",
                  (text, row["text"], line_id))
        t.execute("DELETE FROM lines_fts WHERE rowid = ?", (line_id,))
        t.execute("INSERT INTO lines_fts(rowid, text) VALUES(?, ?)", (line_id, index_text(text)))
        learned = memory.learn_from_fix(t, row["client_id"], f'{row["original"] or ""} {row["text"]}', text, line_id)
    return {"text": text, "edited": True, "words": learned}


def _scrub(request: Request) -> None:
    purge.after_purge(request.app.state.db, request.app.state.backups)


def _note(body: Any, key: str, limit: int) -> str:
    """Something the owner typed about a word, a person or a company. It is
    kept as typed: only the ends are trimmed."""
    value = body.get(key, "") if isinstance(body, dict) else None
    note = companies.clean_note(value, limit)
    if note is None:
        raise bad_request(f"{key} must be text of at most {limit} characters")
    return note


@actions.post("/people")
def add_person(request: Request, body: Any = Body(None)):
    name = _text(body, "name", 60)
    role = _text(body, "role", 60, allow_empty=True) or None
    note = _note(body, "note", companies.MAX_MEANING)
    with request.app.state.db.tx() as t:
        person_id = memory.add_person(t, name, role, note or None)
    if person_id is None:
        raise bad_request("That does not look like a name")
    return {"id": person_id}


@actions.post("/people/{person_id}/note")
def note_person(person_id: int, request: Request, body: Any = Body(None)):
    """The owner's own note on a person. It is context, never a fact."""
    note = _note(body, "note", companies.MAX_MEANING)
    with request.app.state.db.tx() as t:
        if not memory.set_person_note(t, person_id, note):
            raise not_found("No such person")
    _scrub(request)     # the note it replaced is gone from the disk too
    return {"note": note}


@actions.post("/people/{person_id}/approve")
def approve_person(person_id: int, request: Request):
    with request.app.state.db.tx() as t:
        if not memory.approve_person(t, person_id):
            raise not_found("No such person")
    return {"approved": True}


@actions.post("/people/{person_id}/forget")
def forget_person(person_id: int, request: Request):
    with request.app.state.db.tx() as t:
        if not memory.forget_person(t, person_id):
            raise not_found("No such person")
    _scrub(request)
    return {"forgotten": True}


@actions.post("/facts/{fact_id}/approve")
def approve_fact(fact_id: int, request: Request):
    with request.app.state.db.tx() as t:
        if not memory.approve_fact(t, fact_id):
            raise not_found("No such fact")
    return {"approved": True}


@actions.post("/facts/{fact_id}/reject")
def reject_fact(fact_id: int, request: Request):
    with request.app.state.db.tx() as t:
        if not memory.reject_fact(t, fact_id):
            raise not_found("No such fact")
    _scrub(request)
    return {"rejected": True}


@actions.post("/words")
def add_word(request: Request, body: Any = Body(None)):
    """Teaches a word, with what it means and the company it belongs to when
    the owner gave them. Only what is sent is changed on a word already there."""
    word = _text(body, "word", 40)
    with request.app.state.db.tx() as t:
        extra = {}
        if isinstance(body, dict) and "meaning" in body:
            extra["meaning"] = _note(body, "meaning", companies.MAX_MEANING)
        if isinstance(body, dict) and "company_id" in body:
            extra["company_id"] = companies.given(t, body["company_id"])
        if not memory.add_word(t, word, **extra):
            raise bad_request("A word is 2 to 40 characters")
        row = t.one("SELECT id, word FROM words WHERE word_key = ?", (fold(word),))
    return {"id": row["id"], "word": row["word"]}


@actions.post("/words/{word_id}")
def edit_word(word_id: int, request: Request, body: Any = Body(None)):
    """What a word means and which company it belongs to. null is all of them."""
    meaning = _note(body, "meaning", companies.MAX_MEANING)
    with request.app.state.db.tx() as t:
        company_id = companies.given(t, body.get("company_id") if isinstance(body, dict) else None)
        if not memory.set_word(t, word_id, meaning, company_id):
            raise not_found("No such word")
    _scrub(request)     # the meaning it replaced is gone from the disk too
    return {"meaning": meaning, "company_id": company_id}


# --- companies ---------------------------------------------------------------

def _company_fields(body: Any) -> tuple[str, list[str], str]:
    if not isinstance(body, dict):
        raise bad_request("The body must be a JSON object")
    name = companies.clean_name(body.get("name"))
    if name is None:
        raise bad_request(f"name must be one line of 2 to {companies.MAX_NAME} characters")
    aliases = companies.parse_aliases(body.get("aliases"))
    if aliases is None:
        raise bad_request(f"aliases must be at most {companies.MAX_ALIASES} names, each one short line")
    return name, aliases, _note(body, "note", companies.MAX_NOTE)


@actions.post("/companies")
def add_company(request: Request, body: Any = Body(None)):
    name, aliases, note = _company_fields(body)
    with request.app.state.db.tx() as t:
        company_id = companies.add(t, name, aliases, note)
    return {"id": company_id, "name": name}


@actions.post("/companies/{company_id}")
def edit_company(company_id: int, request: Request, body: Any = Body(None)):
    name, aliases, note = _company_fields(body)
    with request.app.state.db.tx() as t:
        if not companies.update(t, company_id, name, aliases, note):
            raise not_found("No such company")
    _scrub(request)     # an older note or name is gone from the disk too
    return {"id": company_id, "name": name}


@actions.post("/companies/{company_id}/remove")
def remove_company(company_id: int, request: Request, body: Any = Body(None)):
    """Removes a company and its tags. `words` says what happens to the words
    that belonged to it: keep them for all companies, or remove them too.
    Recordings are not touched."""
    words = body.get("words", "keep") if isinstance(body, dict) else None
    if words not in ("keep", "remove"):
        raise bad_request("words must be keep or remove")
    with request.app.state.db.tx() as t:
        if not companies.remove(t, company_id, words):
            raise not_found("No such company")
    _scrub(request)
    return {"removed": True}


@actions.post("/recordings/{client_id}/company")
def set_recording_company(client_id: str, request: Request, body: Any = Body(None)):
    """All of a recording belongs to one company, or to none."""
    result = api.set_company(request.app.state, _cid(client_id), body)
    return {"companies": result["companies"]}


@actions.post("/points/{point_id}/company")
def set_point_company(point_id: int, request: Request, body: Any = Body(None)):
    """One point belongs to another company than the model thought."""
    result = api.set_point_company(request.app.state, None, point_id, body)
    return {"companies": result["companies"]}


@actions.post("/words/{word_id}/approve")
def approve_word(word_id: int, request: Request):
    with request.app.state.db.tx() as t:
        if not memory.approve_word(t, word_id):
            raise not_found("No such word")
    return {"approved": True}


@actions.post("/words/{word_id}/remove")
def remove_word(word_id: int, request: Request):
    with request.app.state.db.tx() as t:
        if not memory.remove_word(t, word_id):
            raise not_found("No such word")
    _scrub(request)
    return {"removed": True}


@actions.get("/recordings/{client_id}/status")
def status(client_id: str, request: Request):
    """Asked by an open page while a recording is being worked on."""
    with request.app.state.db.tx() as t:
        row = t.one("SELECT status, hold, title, error FROM recordings WHERE client_id = ?", (_cid(client_id),))
    if row is None:
        raise not_found()
    return {"status": gate.shown(row), "title": row["title"], "error": row["error"]}


router.include_router(actions)
