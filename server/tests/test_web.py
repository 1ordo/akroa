# SPDX-License-Identifier: LicenseRef-Akroa
"""The owner's web page."""
import json
import logging
import uuid

import pytest

from app import memory, notes, web
from conftest import APP_TOKEN, AUTH, MCP_AUTH, MCP_TOKEN, adts

X = {"X-Requested-With": "akroa"}
LINES = [
    {"speaker": "SPEAKER_00", "start": 0.0, "end": 2.0, "text": "Sara will send the pricing deck on Thursday"},
    {"speaker": "SPEAKER_01", "start": 2.0, "end": 4.0, "text": "هنبعت العرض لأحمد يوم الخميس"},
]
MEMORY = {"facts": [{"kind": "promise", "text": "Sara sends the pricing deck Thursday", "line": 1, "person": "Sara", "sensitive": "no"},
                    {"kind": "decision", "text": "Falcon ships in March", "line": 2, "sensitive": "no"},
                    {"kind": "date", "text": "Unsure launch date", "line": 2, "sensitive": "unsure"}],
          "people": [{"name": "Sara", "role": "sales lead"}], "words": ["Falcon"]}


@pytest.fixture(autouse=True)
def fresh_login_counter():
    web._failed_logins.clear()


@pytest.fixture
def signed(server):
    r = server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False)
    assert r.status_code == 303 and r.headers["location"] == "/"
    return server


def make(server, mode="work", **kw):
    server.speech.lines["mic.aac"] = LINES
    server.points.memory = MEMORY
    cid = server.upload(mode=mode, **kw)
    server.work()
    return cid


def find(server, q, show="all"):
    return server.client.post("/search", data={"q": q, "show": show})


def act(server, path, body=None, headers=X):
    return server.client.post(path, json=body or {}, headers=headers)


# --- signing in --------------------------------------------------------------

def test_nothing_is_shown_without_signing_in(server):
    cid = make(server)
    for path in ("/", f"/recordings/{cid}", "/people", "/words", "/review", "/pair", "/connect", "/recordings/nope", "/anything",
                 f"/recordings/{cid}/notes", f"/recordings/{cid}/notes.txt", f"/recordings/{cid}/notes.md"):
        r = server.client.get(path, follow_redirects=False, headers={"Accept": "text/html"})
        # The sign-in page remembers the address, and learns nothing about what is behind it.
        # Only a page is remembered. A file to download is not a place to land after signing in.
        back = "/login" if path == "/" or "." in path else f"/login?next={path}"
        assert r.status_code == 303 and r.headers["location"] == back, path
        assert r.text == ""
    r = act(server, f"/web/recordings/{cid}/delete")
    assert r.status_code == 401 and r.json()["error"]["code"] == "unauthorized"
    assert act(server, "/web/pair-code").status_code == 401
    assert act(server, "/web/connect-codes", {"for": "claude"}).status_code == 401
    page = server.client.get("/login").text
    assert "pricing" not in page and cid not in page


def test_the_bearer_token_does_not_open_the_page_and_the_cookie_does_not_open_the_api(signed):
    assert signed.client.get("/", headers=AUTH, follow_redirects=False).status_code == 200      # the cookie, not the header
    signed.client.cookies.clear()
    assert signed.client.get("/", headers=AUTH, follow_redirects=False).status_code == 303
    signed.client.post("/login", data={"token": APP_TOKEN})
    assert signed.client.get("/api/v1/health").status_code == 401


def test_sign_in(server):
    r = server.client.post("/login", data={"token": "wrong"}, follow_redirects=False)
    assert r.status_code == 401 and "That is not the app token" in r.text and "set-cookie" not in r.headers
    r = server.client.post("/login", data={"token": MCP_TOKEN}, follow_redirects=False)
    assert r.status_code == 401                                     # the read-only token cannot sign in
    r = server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False, headers={"X-Forwarded-Proto": "https"})
    cookie = r.headers["set-cookie"]
    assert "HttpOnly" in cookie and "SameSite=strict" in cookie and "Secure" in cookie and "Path=/" in cookie
    assert APP_TOKEN not in cookie
    # Only a hash of the session id is stored.
    session_id = cookie.split("=", 1)[1].split(";", 1)[0]
    assert session_id not in json.dumps(server.rows("SELECT * FROM sessions"))
    assert server.disk_holds(APP_TOKEN) == [] and server.disk_holds(session_id) == []


def test_too_many_wrong_tokens_are_slowed_down(server):
    for _ in range(8):
        assert server.client.post("/login", data={"token": "wrong"}).status_code == 401
    r = server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False)
    assert r.status_code == 429 and "Too many tries" in r.text


def test_a_stranger_who_guesses_cannot_lock_the_owner_out(server):
    stranger = {"X-Forwarded-For": "203.0.113.9"}
    for _ in range(8):
        assert server.client.post("/login", data={"token": "wrong"}, headers=stranger).status_code == 401
    assert server.client.post("/login", data={"token": APP_TOKEN}, headers=stranger).status_code == 429
    # The owner, from another address, still gets in.
    owner = {"X-Forwarded-For": "198.51.100.4"}
    assert server.client.post("/login", data={"token": APP_TOKEN}, headers=owner, follow_redirects=False).status_code == 303
    # A made-up first entry does not help: only the last one, added by the proxy, counts.
    faked = {"X-Forwarded-For": "198.51.100.4, 203.0.113.9"}
    assert server.client.post("/login", data={"token": APP_TOKEN}, headers=faked).status_code == 429


def test_the_count_of_remembered_addresses_is_bounded(server, monkeypatch):
    monkeypatch.setattr(web, "LOGIN_SOURCES", 3)
    for n in range(10):
        server.client.post("/login", data={"token": "wrong"}, headers={"X-Forwarded-For": f"203.0.113.{n}"})
    assert len(web._failed_logins) == 3


def test_a_form_on_another_site_cannot_sign_in_or_out(signed):
    r = signed.client.post("/login", data={"token": APP_TOKEN}, headers={"Origin": "https://evil.example"}, follow_redirects=False)
    assert r.status_code == 403
    signed.client.post("/logout", headers={"Origin": "https://evil.example"}, follow_redirects=False)
    assert signed.count("sessions") == 1


def test_what_browsers_really_send(server):
    """Chrome marks our own form as same-origin and may still send Origin: null.
    A form on another site is marked cross-site whatever Origin it claims."""
    ours = {"Sec-Fetch-Site": "same-origin", "Origin": "null"}
    r = server.client.post("/login", data={"token": APP_TOKEN}, headers=ours, follow_redirects=False)
    assert r.status_code == 303
    cid = server.upload()
    assert act(server, f"/web/recordings/{cid}/keep", {"keep": True}, headers={**X, **ours}).status_code == 200
    for site in ("cross-site", "same-site", "none"):
        theirs = {**X, "Sec-Fetch-Site": site, "Origin": "http://testserver"}
        assert act(server, f"/web/recordings/{cid}/delete", headers=theirs).status_code == 403, site
        assert server.client.post("/login", data={"token": APP_TOKEN}, headers=theirs, follow_redirects=False).status_code == 403
    assert act(server, f"/web/recordings/{cid}/delete", headers={**X, "Origin": "null"}).status_code == 403
    assert server.status(cid) == "queued"


def test_sign_out_ends_the_session(signed):
    cookie = signed.client.cookies.get("akroa_session")
    assert signed.client.post("/logout", follow_redirects=False).status_code == 303
    signed.client.cookies.set("akroa_session", cookie)
    assert signed.client.get("/", follow_redirects=False).status_code == 303
    assert signed.count("sessions") == 0


def test_pages_carry_the_safety_headers_and_load_nothing_from_outside(signed):
    cid = make(signed)
    for path in ("/", f"/recordings/{cid}", "/people", "/words", "/review", "/pair", "/connect"):
        r = signed.client.get(path)
        assert r.status_code == 200, path
        assert "default-src 'self'" in r.headers["content-security-policy"] and "frame-ancestors 'none'" in r.headers["content-security-policy"]
        assert r.headers["cache-control"] == "no-store" and r.headers["x-content-type-options"] == "nosniff"
        assert r.headers["referrer-policy"] == "same-origin"
        html = r.text
        assert "http://" not in html.replace("http://www.w3.org", "").replace("http://testserver", "") and "https://" not in html, path
        assert "<script>" not in html and " style=" not in html and "onclick" not in html, path     # the policy would block them
    for asset in ("/static/app.css", "/static/app.js"):
        body = signed.client.get(asset).text
        assert "http://" not in body.replace("http://www.w3.org", "") and "https://" not in body and "@import" not in body


def test_the_token_is_on_no_page(signed):
    cid = make(signed)
    for path in ("/", f"/recordings/{cid}", "/people", "/words", "/review", "/pair", "/connect", "/static/app.js"):
        text = signed.client.get(path).text
        assert APP_TOKEN not in text and MCP_TOKEN not in text, path


# --- pages -------------------------------------------------------------------

def test_the_list_and_the_recording_page(signed):
    cid = make(signed)
    home = signed.client.get("/").text
    assert "Test meeting" in home and f'href="/recordings/{cid}"' in home and "Tuesday 22 December 2026" in home
    page = signed.client.get(f"/recordings/{cid}").text
    assert "Sara will send the pricing deck on Thursday" in page and "هنبعت العرض لأحمد يوم الخميس" in page
    assert 'dir="auto"' in page and "They said hello" in page and 'href="#L1"' in page
    assert "Speaker 1" in page and "Speaker 2" in page
    assert "Falcon ships in March" in page and "waits for a yes on Sara" in page and "in review" in page
    assert signed.client.get(f"/recordings/{cid.upper()}").status_code == 200       # Android opens it as it has it


def test_arabic_and_english_points_each_read_from_their_own_side(signed):
    cid = make(signed)
    page = signed.client.get(f"/recordings/{cid}").text
    points = page.split('class="points"', 1)[1].split("</ol>", 1)[0]
    # The whole point takes its direction from its words, so its number and its line numbers move with it.
    assert points.count(' dir="ltr"') == points.count("data-point=") == 1 and "<span dir" not in points
    assert '<li data-point="' in points and 'dir="ltr"><span class="point-text">They said hello</span>' in points


def test_the_stylesheet_fits_the_menu_and_keeps_the_two_fact_lists_apart(signed):
    css = signed.client.get("/static/app.css").text
    links = signed.client.get("/").text.split("data-nav", 1)[1].split("</nav>", 1)[0].count("<a ")
    # The phone menu is one row: its width is counted in one place, and that count is the number of pages.
    assert f".nav {{ --n: {links};" in css and "repeat(6" not in css and "100% / 6" not in css
    for n in range(2, links + 1):
        assert f"a:nth-of-type({n})[aria-current]" in css
    # The Connect page's list of names and values is a <dl>. The memory lists are <ul class="facts">.
    assert "dl.facts {" in css and "\n.facts {" not in css
    assert 'ul class="facts"' in signed.client.get(f"/recordings/{make(signed)}").text
    assert '<dl class="facts">' in signed.client.get("/connect").text


def test_the_buttons_of_a_recording_look_like_buttons(signed):
    cid = make(signed)
    head = signed.client.get(f"/recordings/{cid}").text.split('class="rec-head"', 1)[1].split("</header>", 1)[0]
    actions = head.split('class="actions"', 1)[1]
    assert "data-export" in actions and "data-again" in actions and "data-delete" in actions
    assert 'class="quiet' not in actions                                         # a quiet button there read as stray text
    assert head.count("data-again-form") == 1 and head.count("data-delete") == 1


# --- taking the notes out ------------------------------------------------------

def test_the_notes_as_text(signed):
    cid = make(signed)
    r = signed.client.get(f"/recordings/{cid}/notes.txt")
    assert r.status_code == 200 and r.headers["content-type"] == "text/plain; charset=utf-8"
    assert r.headers["cache-control"] == "no-store" and "attachment" not in r.headers.get("content-disposition", "")
    text = r.text
    assert text.startswith("Test meeting\nTuesday 22 December 2026 · 10:00 · 1:00\n\nPoints\n1. They said hello\n")
    # The transcript comes only when it is asked for, and memory never does.
    assert "pricing deck" not in text and "Falcon ships in March" not in text and "#" not in text
    full = signed.client.get(f"/recordings/{cid}/notes.txt?transcript=1").text
    assert full.startswith(text.rstrip("\n")) and "\n\nTranscript\n" in full
    assert "[0:00] Speaker 1: Sara will send the pricing deck on Thursday\n" in full
    assert "[0:02] Speaker 2: هنبعت العرض لأحمد يوم الخميس\n" in full and "Falcon ships in March" not in full


def test_the_notes_as_a_file_to_keep(signed):
    cid = make(signed)
    act(signed, f"/web/recordings/{cid}/title", {"title": "عرض الأسعار / Q1: plan"})
    r = signed.client.get(f"/recordings/{cid}/notes.md?transcript=1")
    assert r.status_code == 200 and r.headers["content-type"] == "text/markdown; charset=utf-8"
    name = r.headers["content-disposition"]
    # A plain name for old browsers, the real title for the rest, and nothing that could break out of the header.
    assert name.startswith('attachment; filename="notes-2026-12-22.md"; filename*=UTF-8\'\'2026-12-22%20')
    assert name.endswith(".md") and "/" not in name.split("UTF-8''", 1)[1] and ":" not in name.split("UTF-8''", 1)[1]
    name.encode("latin-1")
    text = r.text
    assert text.startswith("# عرض الأسعار / Q1: plan\n\nTuesday 22 December 2026 · 10:00 · 1:00\n\n## Points\n\n1. They said hello\n")
    assert "\n## Transcript\n\n" in text and "**Speaker 1** (0:00): Sara will send the pricing deck on Thursday\n" in text


def test_the_notes_as_a_page_to_print(signed):
    cid = make(signed)
    r = signed.client.get(f"/recordings/{cid}/notes")
    assert r.status_code == 200 and "default-src 'self'" in r.headers["content-security-policy"]
    html = r.text
    assert "<title>Test meeting</title>" in html and "They said hello" in html and "pricing deck" not in html
    assert "/static/notes.css" in html and "/static/notes.js" in html and "<script>" not in html and " style=" not in html
    assert "data-print" in html and 'class="side"' not in html and "data-nav" not in html     # the notes alone, no menu
    assert APP_TOKEN not in html and "http://" not in html.replace("http://www.w3.org", "") and "https://" not in html
    full = signed.client.get(f"/recordings/{cid}/notes?transcript=1").text
    assert "هنبعت العرض لأحمد يوم الخميس" in full and 'dir="auto"' in full and "Speaker 2" in full
    assert "window.print" in signed.client.get("/static/notes.js").text
    # How long it was is in words, and the voices nobody named are only counted.
    assert "Tuesday 22 December 2026 · 10:00 · 1 min" in html and "<dt>Heard</dt>" in html and "2 voices" in html


def test_the_page_to_print_names_a_voice_where_its_turn_opens(signed):
    # Whole sentences, so the pieces of one voice stay separate lines.
    said = [("SPEAKER_00", 0, "The crates came on Monday."), ("SPEAKER_00", 4, "Forty of them."), ("SPEAKER_01", 8, "Good."),
            ("SPEAKER_01", 95, "Back to the crates.")]
    signed.speech.lines["mic.aac"] = [{"speaker": who, "start": float(at), "end": at + 2.0, "text": text} for who, at, text in said]
    cid = signed.upload(ended="2026-12-22T10:02:00+02:00")
    signed.work()
    rows = signed.client.get(f"/recordings/{cid}/notes?transcript=1").text.split('<ol class="lines">', 1)[1].split("</ol>", 1)[0]
    rows = [row for row in rows.split("<li")[1:]]
    # The second line of a turn has the time and no name. The same voice after a long silence is named again.
    assert ['class="opens"' in row for row in rows] == [True, False, True, True]
    assert [row.split("<b", 1)[1].split(">", 1)[1].split("</b>", 1)[0] for row in rows] == ["Speaker 1", "", "Speaker 2", "Speaker 2"]
    assert "<time>0:04</time>" in rows[1] and "Forty of them" in rows[1]
    css = signed.client.get("/static/notes.css").text
    assert "size: A4" in css and "counter(pages)" in css and "fit-content" not in css


def test_a_line_starts_on_the_side_of_most_of_its_letters():
    # An Arabic sentence that opens with an English name still reads from the right.
    assert notes.from_right("Omar قال إنه هيراجع الأرقام يوم الاتنين")
    assert notes.from_right("ممكن نخلي الـ dock schedule يتبعت كل يوم")
    assert not notes.from_right("The dock schedule يعني goes out every morning")
    assert not notes.from_right("0:15 — 12") and not notes.from_right("")


def test_how_long_it_was_in_words():
    from app import notes
    assert [notes.span(ms) for ms in (0, 45_000, 60_000, 31 * 60_000 + 20_000, 60 * 60_000, 72 * 60_000 + 40_000)] == \
        ["0 sec", "45 sec", "1 min", "31 min", "1 h", "1 h 13 min"]
    assert notes.heard([]) == "" and notes.heard([{"speaker": "Speaker"}]) == "1 voice"
    assert notes.heard([{"speaker": "Me"}, {"speaker": "Speaker 2"}, {"speaker": "Me"}]) == "Me, Speaker 2"


def test_hostile_text_stays_text_in_the_notes(signed):
    signed.speech.lines["mic.aac"] = [{"speaker": "SPEAKER_00", "start": 0.0, "end": 2.0, "text": "<script>alert(1)</script> # not a heading"}]
    signed.points.points = {"title": "Test meeting", "points": [{"text": "<img src=x onerror=alert(1)>", "lines": [1]}]}
    cid = signed.upload()
    signed.work()
    html = signed.client.get(f"/recordings/{cid}/notes?transcript=1").text
    assert "<script>alert(1)" not in html and "<img src=x" not in html and "&lt;script&gt;alert(1)" in html
    md = signed.client.get(f"/recordings/{cid}/notes.md?transcript=1")
    assert md.headers["x-content-type-options"] == "nosniff" and "attachment" in md.headers["content-disposition"]
    # What was said never starts a line, so it cannot become a heading where the file is opened.
    assert "\n# " not in md.text and "**Speaker 1** (0:00): <script>alert(1)</script> # not a heading\n" in md.text


def test_the_export_menu_is_there_only_when_there_is_something_to_take(signed):
    cid = make(signed)
    page = signed.client.get(f"/recordings/{cid}").text
    menu = page.split("data-export", 1)[1].split("</details>", 1)[0]
    assert f'href="/recordings/{cid}/notes.md"' in menu and " download" in menu
    assert f'href="/recordings/{cid}/notes"' in menu and 'target="_blank"' in menu
    for control in ("data-export-copy", "data-export-share", "data-export-transcript"):
        assert control in menu
    kept = signed.upload(mode="private")
    signed.work()
    page = signed.client.get(f"/recordings/{kept}").text
    assert 'data-status="unprocessed"' in page and "data-export" not in page
    # Asked for by hand, a recording with nothing made from it gives its title and nothing invented.
    assert signed.client.get(f"/recordings/{kept}/notes.txt?transcript=1").text == "Untitled recording\nTuesday 22 December 2026 · 10:00 · 1:00\n"


def test_notes_of_an_unknown_recording_are_a_404(signed):
    for tail in ("notes", "notes.txt", "notes.md"):
        assert signed.client.get(f"/recordings/{uuid.uuid4()}/{tail}").status_code == 404
        assert signed.client.get(f"/recordings/nope/{tail}").status_code == 404


def test_unknown_recording_is_a_404_page(signed):
    r = signed.client.get(f"/recordings/{uuid.uuid4()}")
    assert r.status_code == 404 and "Nothing here" in r.text
    assert signed.client.get("/recordings/nope").status_code == 404
    r = signed.client.get("/nothing-here", headers={"Accept": "text/html"})
    assert r.status_code == 404 and "Nothing here" in r.text


@pytest.mark.private_full
def test_search(signed):
    cid = make(signed)
    private = make(signed, mode="private", started="2026-12-22T12:00:00+02:00", ended="2026-12-22T12:01:00+02:00")
    page = find(signed, "احمد").text
    assert "2 lines for" in page and f'/recordings/{cid}#L2' in page and f'/recordings/{private}#L2' in page
    page = find(signed, "pricing", show="private").text
    assert "1 line for" in page and f'/recordings/{private}#L1' in page and f'/recordings/{cid}#L1' not in page
    assert "No line matches" in find(signed, "zzzz").text
    for q in ('"', "*", "a OR b", "NEAR(", "%", "_", "\\"):
        assert find(signed, q).status_code == 200, q


def test_searched_words_never_travel_in_the_address(signed):
    cid = make(signed)
    # A word in the address is ignored: the page answers as if nothing was searched.
    page = signed.client.get("/", params={"q": "pricing"}).text
    assert "lines for" not in page and f"/recordings/{cid}#L1" not in page
    # The page itself never builds an address with the words in it.
    page = find(signed, "pricing").text
    assert "1 line for" in page and "q=pricing" not in page and 'method="get"' not in page
    # Searching needs a sign-in and our own page, like every other button.
    assert signed.client.post("/search", data={"q": "pricing"}, headers={"Origin": "https://evil.example"}).status_code == 403
    signed.client.cookies.clear()
    r = signed.client.post("/search", data={"q": "pricing"}, follow_redirects=False)
    assert r.status_code == 303 and r.headers["location"] == "/login" and "pricing" not in r.text


def test_hostile_text_is_shown_as_text(signed):
    evil = '<script>alert(1)</script><img src=x onerror=alert(2)>"\'>'
    signed.speech.lines["mic.aac"] = [{"speaker": evil, "start": 0, "end": 1, "text": evil}]
    signed.points.points = {"title": evil, "points": [{"text": evil, "lines": [1]}]}
    signed.points.memory = {"facts": [{"kind": "decision", "text": evil, "line": 1, "sensitive": "no"},
                                      {"kind": "role", "text": "A role " + evil, "line": 1, "person": "Mallory", "sensitive": "no"}],
                            "people": [{"name": "Mallory", "role": evil}], "words": ["Kestrel"]}
    cid = signed.upload(apps=[{"bundle_id": "x", "name": evil}], source="call")
    signed.work()
    act(signed, f"/web/recordings/{cid}/speakers", {"label": f"mic:{evil}", "name": evil[:60]})
    with signed.db.tx() as t:
        memory.add_word(t, evil[:40])
    pages = {path: signed.client.get(path).text for path in ("/", f"/recordings/{cid}", "/review", "/people", "/words")}
    pages["search"] = find(signed, "alert").text
    pages["search for the text itself"] = find(signed, evil).text
    for path, html in pages.items():
        assert "<script>alert" not in html and "<img src=x" not in html, path
        assert "&lt;script&gt;" in html, path


# --- buttons -----------------------------------------------------------------

def test_a_button_pressed_from_another_site_does_nothing(signed):
    cid = make(signed)
    assert act(signed, f"/web/recordings/{cid}/delete", headers={}).status_code == 403                 # no header: a plain form
    assert act(signed, f"/web/recordings/{cid}/delete", headers={**X, "Origin": "https://evil.example"}).status_code == 403
    assert signed.client.post(f"/web/recordings/{cid}/delete", data={"x": "1"}).status_code == 403
    assert signed.status(cid) == "done"
    assert act(signed, f"/web/recordings/{cid}/delete", headers={**X, "Origin": "http://testserver"}).status_code == 200


def test_fix_a_line(signed):
    cid = make(signed)
    line = signed.rows("SELECT id FROM segments ORDER BY idx")[0]["id"]
    r = act(signed, f"/web/lines/{line}", {"text": "  Sara will send the   Kestrel deck on Thursday "})
    assert r.json() == {"text": "Sara will send the Kestrel deck on Thursday", "edited": True, "words": 1}
    row = signed.rows("SELECT text, original FROM segments WHERE id = ?", (line,))[0]
    assert row == {"text": "Sara will send the Kestrel deck on Thursday", "original": "Sara will send the pricing deck on Thursday"}
    assert "1 line for" in find(signed, "kestrel").text
    assert "No line matches" in find(signed, "pricing").text
    assert signed.count("words", "word = 'Kestrel' AND status = 'proposed'") == 1       # proposed, not taught
    # A second fix keeps the first original.
    act(signed, f"/web/lines/{line}", {"text": "Sara sends it Thursday"})
    assert signed.rows("SELECT original FROM segments WHERE id = ?", (line,))[0]["original"].startswith("Sara will send the pricing")
    for bad in ({"text": ""}, {"text": "   "}, {"text": 5}, {}, {"text": "x" * 5000}):
        assert act(signed, f"/web/lines/{line}", bad).status_code == 400
    assert act(signed, "/web/lines/999999", {"text": "x"}).status_code == 404


def test_a_fix_proposes_names_and_terms_not_ordinary_words(signed):
    make(signed)
    first, second = [r["id"] for r in signed.rows("SELECT id FROM segments ORDER BY idx")]
    said = lambda: sorted(r["word"] for r in signed.rows("SELECT word FROM words WHERE status = 'proposed' AND word != 'Falcon'"))
    # "Okay" only starts the sentence, "from" and "soon" are ordinary, "Thursday" was already there.
    r = act(signed, f"/web/lines/{first}", {"text": "Okay, Sara will send the deck from Zephyr on Thursday soon."})
    assert r.json()["words"] == 1 and said() == ["Zephyr"]
    # A term with a digit or an inner capital counts even at the start. Punctuation around it does not matter.
    act(signed, f"/web/lines/{first}", {"text": "B2B and (NorthPine) are in the Zephyr deck."})
    assert said() == ["B2B", "NorthPine", "Zephyr"]
    # A word another line already has is one the speech model can spell: Arabic or English.
    act(signed, f"/web/lines/{first}", {"text": "The Falcon deck goes to الخميس and Thursday"})
    assert said() == ["B2B", "NorthPine", "Zephyr"]
    # A new Arabic word has no capital to go by, so it is proposed and waits for a yes.
    # Two-letter words such as "مع" are never proposed.
    assert act(signed, f"/web/lines/{second}", {"text": "هنبعت العرض لأحمد يوم الخميس مع الكاتالوج"}).json()["words"] == 1
    assert said() == ["B2B", "NorthPine", "Zephyr", "الكاتالوج"]
    assert signed.count("words", "status = 'active'") == 0             # nothing is taught without a yes


@pytest.mark.private_full
def test_fixing_a_line_in_a_private_recording_teaches_nothing(signed):
    make(signed, mode="private")
    line = signed.rows("SELECT id FROM segments ORDER BY idx")[0]["id"]
    assert act(signed, f"/web/lines/{line}", {"text": "Sara will send the Kestrel deck"}).json()["words"] == 0
    assert signed.count("words") == 0


def test_name_a_voice(signed):
    cid = make(signed)
    r = act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:SPEAKER_01", "name": "Ahmed"})
    assert r.json() == {"label": "mic:SPEAKER_01", "labels": ["mic:SPEAKER_01"], "name": "Ahmed", "person_id": None,
                        "remembered": 0, "sample_removed": False}
    assert ">Ahmed<" in signed.client.get(f"/recordings/{cid}").text
    assert signed.count("people", "name = 'Ahmed'") == 0             # a label on this recording, not a person in memory
    r = signed.client.post("/mcp/", headers=MCP_AUTH, json={"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": {"name": "get_transcript", "arguments": {"id": cid}}})
    assert json.loads(r.json()["result"]["content"][0]["text"])["lines"][1]["speaker"] == "Ahmed"
    assert act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:SPEAKER_01", "name": ""}).json()["name"] == "Speaker 2"
    assert act(signed, f"/web/recordings/{cid}/speakers", {"label": "nobody", "name": "X"}).status_code == 404


@pytest.mark.private_full
def test_mode_keep_title_redo_delete(signed):
    cid = make(signed)
    assert signed.count("facts") == 3
    assert act(signed, f"/web/recordings/{cid}/mode", {"mode": "private"}).json()["mode"] == "private"
    assert signed.count("facts") == 0 and signed.count("people") == 0 and signed.count("words") == 0
    assert act(signed, f"/web/recordings/{cid}/mode", {"mode": "public"}).status_code == 400
    assert act(signed, f"/web/recordings/{cid}/keep", {"keep": True}).json() == {"keep": True}
    assert signed.rows("SELECT keep_audio FROM recordings")[0]["keep_audio"] == 1
    assert act(signed, f"/web/recordings/{cid}/keep", {"keep": "yes"}).status_code == 400
    assert act(signed, f"/web/recordings/{cid}/title", {"title": " Budget   review "}).json() == {"title": "Budget review"}
    assert act(signed, f"/web/recordings/{cid}/title", {"title": ""}).status_code == 400
    assert act(signed, f"/web/recordings/{cid}/redo").json() == {"status": "queued"}
    assert act(signed, f"/web/recordings/{cid}/redo").status_code == 409
    signed.work()
    assert signed.status(cid) == "done" and len(signed.points.asked("points")) == 2 and len(signed.speech.calls) == 1
    assert signed.points.asked("memory").__len__() == 1               # still Private: memory was not asked again
    assert signed.client.get(f"/web/recordings/{cid}/status", headers=X).json()["status"] == "done"
    assert act(signed, f"/web/recordings/{cid}/delete").json() == {"deleted": True}
    assert signed.count("recordings") == 0 and signed.count("tombstones") == 1
    assert not signed.audio.folder(cid).exists()
    assert act(signed, f"/web/recordings/{cid}/delete").status_code == 404


def test_making_points_again_does_not_bring_back_what_was_removed(signed):
    cid = make(signed)
    sara = signed.rows("SELECT id FROM people")[0]["id"]
    falcon = signed.rows("SELECT id FROM facts WHERE text = 'Falcon ships in March'")[0]["id"]
    act(signed, f"/web/people/{sara}/forget")                          # no to Sara
    act(signed, f"/web/facts/{falcon}/reject")                         # and to a fact that was kept
    before = signed.rows("SELECT text, status FROM facts ORDER BY id")
    act(signed, f"/web/recordings/{cid}/redo"); signed.work()
    assert signed.status(cid) == "done" and len(signed.points.asked("points")) == 2
    assert len(signed.points.asked("memory")) == 1                     # memory was not asked again
    assert signed.rows("SELECT text, status FROM facts ORDER BY id") == before
    assert signed.count("people") == 0 and signed.count("facts", "text LIKE 'Falcon%'") == 0


def test_making_points_again_makes_memory_if_it_never_succeeded(signed):
    signed.speech.lines["mic.aac"] = LINES
    signed.points.memory = MEMORY
    signed.points.raw["memory"] = "sorry, I cannot answer that"
    cid = signed.upload()
    for _ in range(8):                                                 # every try, without waiting out the pauses between them
        signed.work()
        with signed.db.tx() as t:
            t.execute("UPDATE recordings SET next_attempt_ms = 0 WHERE status = 'queued'")
    row = signed.rows("SELECT status, error, need_memory FROM recordings")[0]
    assert row["status"] == "done" and row["need_memory"] == 1 and row["error"].startswith("Memory could not be updated")
    assert signed.count("facts") == 0
    signed.points.raw.clear()
    act(signed, f"/web/recordings/{cid}/redo"); signed.work()
    assert signed.count("facts") == 3 and signed.rows("SELECT error, need_memory FROM recordings") == [{"error": None, "need_memory": 0}]


def test_review_people_facts_and_words(signed):
    cid = make(signed)
    page = signed.client.get("/review").text
    assert "Sara" in page and "sales lead" in page and "Unsure launch date" in page and "Falcon" in page
    assert 'data-review-count>3<' in page                              # one person, one fact, one word
    sara = signed.rows("SELECT id FROM people")[0]["id"]
    unsure = signed.rows("SELECT id FROM facts WHERE status = 'review'")[0]["id"]
    word = signed.rows("SELECT id FROM words")[0]["id"]
    assert act(signed, f"/web/people/{sara}/approve").json() == {"approved": True}
    assert act(signed, f"/web/facts/{unsure}/approve").json() == {"approved": True}
    assert act(signed, f"/web/words/{word}/approve").json() == {"approved": True}
    assert signed.rows("SELECT DISTINCT status FROM facts") == [{"status": "kept"}]
    assert "All clear" in signed.client.get("/review").text
    people = signed.client.get("/people").text
    assert "Sara" in people and "Sara sends the pricing deck Thursday" in people and "Falcon ships in March" in people
    assert "Falcon" in signed.client.get("/words").text

    # Taking things back removes them from the disk as well.
    signed.app.state.backups.make()
    assert act(signed, f"/web/people/{sara}/forget").json() == {"forgotten": True}
    assert signed.count("people") == 0 and signed.count("facts", "text LIKE 'Sara%'") == 0
    assert signed.disk_holds("Sara sends the pricing deck Thursday") == [] and signed.disk_holds("sales lead") == []
    assert act(signed, f"/web/facts/{unsure}/reject").json() == {"rejected": True}
    assert signed.disk_holds("Unsure launch date") == []
    assert act(signed, f"/web/words/{word}/remove").json() == {"removed": True}
    for path in (f"/web/people/{sara}/approve", f"/web/people/{sara}/forget", f"/web/facts/{unsure}/approve",
                 f"/web/facts/{unsure}/reject", f"/web/words/{word}/approve", f"/web/words/{word}/remove"):
        assert act(signed, path).status_code == 404, path


def test_a_yes_on_a_person_does_not_keep_a_fact_that_needs_its_own_check(signed):
    signed.speech.lines["mic.aac"] = LINES
    signed.points.memory = {"facts": [
        {"kind": "promise", "text": "Sara sends the deck", "line": 1, "person": "Sara", "sensitive": "no"},
        {"kind": "date", "text": "Sara sees the doctor tomorrow", "line": 2, "person": "Sara", "sensitive": "no"}],
        "people": [{"name": "Sara"}], "words": []}
    signed.upload(); signed.work()
    assert signed.rows("SELECT text, status FROM facts ORDER BY id") == [
        {"text": "Sara sends the deck", "status": "held"}, {"text": "Sara sees the doctor tomorrow", "status": "review"}]
    page = signed.client.get("/review").text
    card = page.split('class="ask-card', 2)[1]
    assert "Sara sends the deck" in card and "doctor" not in card
    assert "1 more about Sara needs a separate check below" in card
    sara = signed.rows("SELECT id FROM people")[0]["id"]
    act(signed, f"/web/people/{sara}/approve")
    assert signed.rows("SELECT status FROM facts ORDER BY id") == [{"status": "kept"}, {"status": "review"}]
    r = signed.client.post("/mcp/", headers=MCP_AUTH, json={"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": {"name": "list_facts", "arguments": {}}})
    assert "doctor" not in r.text and "Sara sends the deck" in r.text


def test_add_a_person_and_a_word_by_hand(signed):
    assert act(signed, "/web/people", {"name": "Mona Zidan", "role": "designer"}).status_code == 200
    assert signed.rows("SELECT name, role, status, origin FROM people") == [
        {"name": "Mona Zidan", "role": "designer", "status": "approved", "origin": "manual"}]
    assert act(signed, "/web/people", {"name": "x"}).status_code == 400
    assert act(signed, "/web/people", {"name": "two\nlines"}).status_code == 200      # spaces are tidied first
    assert act(signed, "/web/words", {"word": "NorthPine"}).json()["word"] == "NorthPine"
    assert act(signed, "/web/words", {"word": "a"}).status_code == 400
    assert signed.rows("SELECT word, status FROM words") == [{"word": "NorthPine", "status": "active"}]


# --- pairing -----------------------------------------------------------------

def test_the_pairing_code_holds_the_address_and_the_token_in_the_shape_android_reads(signed, monkeypatch):
    import segno
    seen = []
    real = segno.make
    monkeypatch.setattr(web.segno, "make", lambda data, **kw: seen.append(data) or real(data, **kw))
    r = act(signed, "/web/pair-code", headers={**X, "X-Forwarded-Proto": "https", "X-Forwarded-Host": "box.example.ts.net:10445",
                                                "Origin": "https://box.example.ts.net:10445"})
    data = r.json()
    assert json.loads(seen[0]) == {"url": "https://box.example.ts.net:10445", "token": APP_TOKEN}
    assert data["link"] == f"akroa://pair?url=https%3A%2F%2Fbox.example.ts.net%3A10445&token={APP_TOKEN}"
    assert data["svg"].startswith("<svg") and "<script" not in data["svg"] and "style=" not in data["svg"]
    assert APP_TOKEN not in data["svg"] and r.headers.get("cache-control") != "public"


def test_the_address_in_the_code_can_be_fixed_by_setting(tmp_path):
    from conftest import Server
    s = Server(tmp_path / "d", public_url="https://my-box.example.ts.net:10445")
    s.client.post("/login", data={"token": APP_TOKEN})
    assert act(s, "/web/pair-code").json()["url"] == "https://my-box.example.ts.net:10445"
    assert "https://my-box.example.ts.net:10445" in s.client.get("/pair").text
    s.db.close()


# --- logs --------------------------------------------------------------------

def test_tokens_never_reach_the_logs(server, caplog):
    caplog.set_level(logging.DEBUG)
    cid = make(server)
    server.client.post("/login", data={"token": APP_TOKEN})
    server.client.post("/login", data={"token": "wrong-" + MCP_TOKEN})
    server.client.get(f"/api/v1/recordings/{cid}", headers={"Authorization": f"Bearer {APP_TOKEN}x"})
    server.client.get(f"/?token={APP_TOKEN}")
    act(server, "/web/pair-code")
    server.client.post("/mcp/", headers=MCP_AUTH, json={"jsonrpc": "2.0", "id": 1, "method": "nope"})
    logging.getLogger("akroa").warning("a careless line with %s in it", APP_TOKEN)
    logging.getLogger("uvicorn.access").info('127.0.0.1 - "GET /?token=%s HTTP/1.1" 200', MCP_TOKEN)
    text = "\n".join(r.getMessage() for r in caplog.records)
    assert "careless line" in text and "[hidden]" in text
    assert APP_TOKEN not in text and MCP_TOKEN not in text
    # What was said is not logged either.
    assert "pricing deck" not in text and "العرض" not in text and "Falcon" not in text


def test_a_link_to_a_recording_survives_signing_in(server):
    """The Android app opens {server}/recordings/{id}. The first time, the
    browser has no session yet, and the page asked for must not be lost."""
    cid = "0b6f1c1e-3c55-4c7e-9d59-2f0a4a6b7c8d"
    r = server.client.get(f"/recordings/{cid}", headers={"Accept": "text/html"}, follow_redirects=False)
    assert r.status_code == 303 and r.headers["location"] == f"/login?next=/recordings/{cid}"
    page = server.client.get(r.headers["location"])
    assert f'name="next" value="/recordings/{cid}"' in page.text
    r = server.client.post("/login", data={"token": APP_TOKEN, "next": f"/recordings/{cid}"}, follow_redirects=False)
    assert r.status_code == 303 and r.headers["location"] == f"/recordings/{cid}"


def test_a_wrong_token_keeps_the_page_that_was_asked_for(server):
    r = server.client.post("/login", data={"token": "wrong", "next": "/review"})
    assert r.status_code == 401 and 'name="next" value="/review"' in r.text


@pytest.mark.parametrize("bad", ["//evil.example", "https://evil.example", "/\\evil.example", "/x?y=//evil.example",
                                 "/login", "javascript:alert(1)", "/" + "a" * 300, "evil.example", ""])
def test_signing_in_never_sends_the_browser_to_another_site(server, bad):
    r = server.client.post("/login", data={"token": APP_TOKEN, "next": bad}, follow_redirects=False)
    assert r.status_code == 303 and r.headers["location"] == "/"
    assert 'name="next"' not in server.client.get("/login", params={"next": bad}).text


# --- connecting Claude and the API -------------------------------------------

def test_the_connect_page_shows_the_commands_and_never_a_token(signed):
    page = signed.client.get("/connect", headers={"X-Forwarded-Proto": "https", "X-Forwarded-Host": "box.example.ts.net"}).text
    assert APP_TOKEN not in page and MCP_TOKEN not in page
    assert "claude mcp add --transport http --scope user akroa https://box.example.ts.net/mcp/" in page
    assert f"Bearer {web.MASK}" in page and "mcp-remote" in page
    assert "https://box.example.ts.net/api/v1/" in page
    for tool in ("list_recordings", "get_transcript", "search", "list_companies"):
        assert f"<code>{tool}</code>" in page


def test_the_commands_come_with_their_token_only_when_asked(signed):
    h = {**X, "X-Forwarded-Proto": "https", "X-Forwarded-Host": "box.example.ts.net", "Origin": "https://box.example.ts.net"}
    claude = act(signed, "/web/connect-codes", {"for": "claude"}, headers=h).json()["codes"]
    assert set(claude) == {"claude_code", "desktop"}
    assert claude["claude_code"] == ("claude mcp add --transport http --scope user akroa https://box.example.ts.net/mcp/ "
                                     f'--header "Authorization: Bearer {MCP_TOKEN}"')
    desktop = json.loads(claude["desktop"])["mcpServers"]["akroa"]
    assert desktop["command"] == "npx" and "https://box.example.ts.net/mcp/" in desktop["args"]
    assert desktop["env"] == {"AKROA_AUTH": f"Bearer {MCP_TOKEN}"}
    # Claude gets the read-only token. The app token is never in that answer.
    assert APP_TOKEN not in json.dumps(claude)

    api_codes = act(signed, "/web/connect-codes", {"for": "api"}, headers=h).json()["codes"]
    assert api_codes == {"curl": f'curl -H "Authorization: Bearer {APP_TOKEN}" https://box.example.ts.net/api/v1/companies'}
    assert act(signed, "/web/connect-codes", {"for": "both"}, headers=h).status_code == 400
    assert act(signed, "/web/connect-codes", headers=h).status_code == 400


def test_the_command_for_claude_code_really_opens_the_mcp(signed):
    code = act(signed, "/web/connect-codes", {"for": "claude"}).json()["codes"]["claude_code"]
    header = code.split('--header "')[1].rstrip('"')
    name, value = header.split(": ", 1)
    signed.client.cookies.clear()
    r = signed.client.post("/mcp/", headers={name: value}, json={"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
    assert r.status_code == 200
    listed = {t["name"] for t in r.json()["result"]["tools"]}
    page_tools = {t["name"] for t in web.mcp.TOOLS}
    assert listed == page_tools


def test_every_route_of_the_api_has_its_line_on_the_connect_page(signed):
    real = {(method, route.path) for route in web.api.router.routes
            for method in route.methods if method not in ("HEAD", "OPTIONS")}
    assert len(real) > 10 and all(path.startswith("/api/v1/") for _, path in real)
    assert set(web.API_ROUTES) == real
    page = signed.client.get("/connect").text
    for (method, path), what in web.API_ROUTES.items():
        assert f"<b>{method}</b> {path.removeprefix('/api/v1')}" in page
