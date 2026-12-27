# SPDX-License-Identifier: LicenseRef-Akroa
"""Cutting parts out of a recording, taking a cut back, and running the
transcript, the speakers or the points again."""
import json

from conftest import APP_TOKEN, AUTH, MCP_AUTH, adts
from test_privacy_flow import mcp as mcp_call

BASE = "/api/v1"

TALK = [
    {"speaker": "SPEAKER_00", "start": 0.0, "end": 4.0, "text": "we ship the blue crates on Monday"},
    {"speaker": "SPEAKER_01", "start": 5.0, "end": 9.0, "text": "my cousin bought a zeppelin last week"},
    {"speaker": "SPEAKER_01", "start": 12.0, "end": 14.0, "text": "it is parked behind the bakery"},     # after a pause: its own line
    {"speaker": "SPEAKER_00", "start": 15.0, "end": 19.0, "text": "and the invoice goes out on Friday"},
]
POINTS = {"title": "Crates and invoices", "points": [
    {"text": "The blue crates ship on Monday.", "lines": [1]},
    {"text": "A cousin bought a zeppelin.", "lines": [2, 3]},
    {"text": "The invoice goes out on Friday.", "lines": [4]}]}


SOUND = adts(200)


def made(server, **kw):
    server.speech.default = TALK
    server.points.points = POINTS
    cid = server.upload(tracks={"mic": SOUND}, **kw)
    server.work()
    return cid


def mcp(server, name, **args):
    is_error, text = mcp_call(server, name, **args)
    assert not is_error, text
    return json.loads(text)


def sign_in(server):
    r = server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False)
    assert r.status_code == 303


def cut(server, cid, **body):
    return server.client.post(f"{BASE}/recordings/{cid}/cuts", json=body, headers=AUTH)


def test_a_cut_takes_the_part_out_of_everything_that_reads_the_recording(server):
    cid = made(server)
    r = cut(server, cid, from_line=2, to_line=3)
    assert r.status_code == 200
    body = r.json()
    assert [ln["n"] for ln in body["lines"]] == [1, 4]                 # the other lines keep their numbers
    assert body["cuts"] == [{"id": body["cuts"][0]["id"], "start_ms": 5000, "end_ms": 14000, "lines": 2}]
    assert [p["text"] for p in body["points"]] == ["The blue crates ship on Monday.", "The invoice goes out on Friday."]
    assert body["points_stale"] is True and body["status"] == "done"   # no model was asked
    assert len(server.points.asked("points")) == 1
    # Claude
    assert "zeppelin" not in json.dumps(mcp(server, "get_transcript", id=cid))
    assert mcp(server, "get_transcript", id=cid)["line_count"] == 2
    assert mcp(server, "search", query="zeppelin")["hits"] == [] and len(mcp(server, "search", query="crates")["hits"]) == 1
    assert "zeppelin" not in json.dumps(mcp(server, "get_recording", id=cid))
    # The notes that are exported
    sign_in(server)
    notes = server.client.get(f"/recordings/{cid}/notes.md?transcript=1").text
    assert "zeppelin" not in notes and "bakery" not in notes and "blue crates" in notes
    # The sound is whole
    assert server.audio.path(cid, "mic").read_bytes() == SOUND


def test_a_cut_can_be_taken_back(server):
    cid = made(server)
    cut_id = cut(server, cid, from_line=2, to_line=3).json()["cuts"][0]["id"]
    r = server.client.delete(f"{BASE}/recordings/{cid}/cuts/{cut_id}", headers=AUTH)
    assert r.status_code == 200 and r.json()["cuts"] == []
    assert [ln["n"] for ln in r.json()["lines"]] == [1, 2, 3, 4]
    assert "zeppelin" in json.dumps(mcp(server, "get_transcript", id=cid))
    # Its point does not come back by itself: the page offers to make the points again.
    assert len(r.json()["points"]) == 2 and r.json()["points_stale"] is True
    assert server.client.delete(f"{BASE}/recordings/{cid}/cuts/{cut_id}", headers=AUTH).status_code == 404


def test_cuts_are_given_in_time_too_and_join_when_they_touch(server):
    cid = made(server)
    assert cut(server, cid, start_ms=4500, end_ms=9500).json()["cuts"][0]["lines"] == 1
    body = cut(server, cid, start_ms=9000, end_ms=14500).json()
    assert [(c["start_ms"], c["end_ms"], c["lines"]) for c in body["cuts"]] == [(4500, 14500, 2)]
    for bad in ({}, {"start_ms": 5000}, {"start_ms": 5000, "end_ms": 5050}, {"from_line": 0}, {"from_line": 3, "to_line": 2},
                {"from_line": 90}, {"start_ms": "a", "end_ms": 9}, [], None):
        assert cut(server, cid, **bad).status_code == 400 if isinstance(bad, dict) else True
    assert server.client.post(f"{BASE}/recordings/{cid}/cuts", json=[1], headers=AUTH).status_code == 400
    assert cut(server, cid, from_line=1).status_code == 200            # one line alone
    assert server.client.post(f"{BASE}/recordings/{cid}/cuts", json={"from_line": 1}, headers=MCP_AUTH).status_code == 403


def test_points_made_again_do_not_see_the_cut_part(server):
    cid = made(server)
    cut(server, cid, from_line=2, to_line=3)
    r = server.client.post(f"{BASE}/recordings/{cid}/again", json={"what": "points"}, headers=AUTH)
    assert r.status_code == 200 and r.json()["status"] == "queued"
    server.work()
    asked = server.points.asked("points")[-1]["user"]
    assert "zeppelin" not in asked and "[1] " in asked and "[4] " in asked and "[2] " not in asked
    body = server.client.get(f"{BASE}/recordings/{cid}/result", headers=AUTH).json()
    assert body["points_stale"] is False
    # A point that cites a cut line anyway is not kept.
    assert [p["lines"] for p in body["points"]] == [[1], [4]]


def test_memory_from_a_cut_part_is_out_and_comes_back_with_it(server):
    server.points.memory = {"facts": [{"kind": "decision", "text": "The zeppelin stays behind the bakery", "line": 3,
                                       "person": None, "sensitive": "no"}], "people": [], "words": []}
    cid = made(server)
    sign_in(server)
    with server.db.tx() as t:
        t.execute("UPDATE facts SET status = 'kept'")
    assert "zeppelin" in json.dumps(mcp(server, "list_facts"))
    cut_id = cut(server, cid, from_line=3).json()["cuts"][0]["id"]
    assert "zeppelin" not in json.dumps(mcp(server, "list_facts"))
    assert "zeppelin stays" not in server.client.get(f"/recordings/{cid}").text.split("What was said")[0]
    server.client.delete(f"{BASE}/recordings/{cid}/cuts/{cut_id}", headers=AUTH)
    assert "zeppelin" in json.dumps(mcp(server, "list_facts"))


def test_a_voice_heard_only_in_the_cut_part_is_not_listed(server):
    cid = made(server)
    body = cut(server, cid, start_ms=4500, end_ms=14500).json()
    assert [s["name"] for s in body["speakers"]] == ["Speaker 1"]
    assert mcp(server, "get_recording", id=cid)["speakers"] == ["Speaker 1"]


def test_hearing_again_takes_the_language_and_the_number_of_people(server):
    cid = made(server)
    cut(server, cid, from_line=2, to_line=3)
    r = server.client.post(f"{BASE}/recordings/{cid}/again", headers=AUTH,
                           json={"what": "transcript", "language": "AR", "speakers": {"mic": 2}})
    assert r.status_code == 200 and r.json()["status"] == "queued"
    server.work()
    params = server.speech.calls[-1]["params"]
    assert params["language"] == "ar" and params["min_speakers"] == "2" and params["max_speakers"] == "2"
    body = server.client.get(f"{BASE}/recordings/{cid}/result", headers=AUTH).json()
    assert body["language"] == "ar" and body["speaker_counts"] == {"mic": 2}
    assert [ln["n"] for ln in body["lines"]] == [1, 4] and len(body["cuts"]) == 1     # the cut holds in the new lines
    # Back to whatever each piece is in, and to a number the server finds.
    server.client.post(f"{BASE}/recordings/{cid}/again", headers=AUTH,
                       json={"what": "transcript", "language": "auto", "speakers": {"mic": None}})
    server.work()
    params = server.speech.calls[-1]["params"]
    assert "language" not in params and "min_speakers" not in params


def test_speakers_again_without_a_number_hears_nothing_again(server):
    cid = made(server)
    calls = len(server.speech.calls)
    r = server.client.post(f"{BASE}/recordings/{cid}/again", json={"what": "speakers"}, headers=AUTH)
    assert r.status_code == 200 and r.json()["status"] == "done"
    assert server.rows("SELECT need_voices FROM recordings")[0]["need_voices"] == 1
    server.work()
    assert len(server.speech.calls) == calls
    # With a number it is heard again.
    server.client.post(f"{BASE}/recordings/{cid}/again", json={"what": "speakers", "speakers": {"mic": 3}}, headers=AUTH)
    server.work()
    assert len(server.speech.calls) == calls + 1 and server.speech.calls[-1]["params"]["max_speakers"] == "3"


def test_again_says_no_to_what_it_cannot_do(server):
    cid = made(server)
    url = f"{BASE}/recordings/{cid}/again"
    for bad in ({}, {"what": "everything"}, {"what": "transcript", "language": "klingon"}, {"what": "transcript", "language": 7},
                {"what": "speakers", "speakers": {"mic": 0}}, {"what": "speakers", "speakers": {"mic": 9}},
                {"what": "speakers", "speakers": {"tape": 2}}, {"what": "speakers", "speakers": [2]}):
        assert server.client.post(url, json=bad, headers=AUTH).status_code == 400, bad
    assert server.client.post(url, json={"what": "points"}, headers=MCP_AUTH).status_code == 403
    server.client.post(url, json={"what": "points"}, headers=AUTH)
    assert server.client.post(url, json={"what": "points"}, headers=AUTH).status_code == 409           # busy
    assert cut(server, cid, from_line=1).status_code == 409


def test_an_older_database_gets_the_cut_columns(tmp_path):
    from conftest import Server
    s = Server(tmp_path / "data")
    try:
        cols = {r["name"] for r in s.rows("PRAGMA table_info(segments)")} | {r["name"] for r in s.rows("PRAGMA table_info(recordings)")}
        assert {"hidden", "points_stale", "language", "speaker_counts", "point_names"} <= cols
        assert s.rows("SELECT value FROM meta WHERE key = 'schema'")[0]["value"] == "6"
    finally:
        s.db.close()


# --- the page ------------------------------------------------------------------

PAGE = {"Origin": "http://testserver", "X-Requested-With": "akroa"}


def test_the_page_cuts_puts_back_and_runs_again(server):
    cid = made(server)
    sign_in(server)
    page = server.client.get(f"/recordings/{cid}").text
    # The strip from start to end, a way to start a cut on every line, and the panel for running it again.
    assert "data-strip-bar" in page and page.count("data-cut-from") == 4 and "data-cutbar" in page
    assert "data-again-form" in page and 'name="language"' in page and 'name="speakers_mic"' in page
    assert "cutrow" not in page and "data-stale" not in page

    r = server.client.post(f"/web/recordings/{cid}/cuts", json={"from_line": 2, "to_line": 3}, headers=PAGE)
    assert r.status_code == 200 and [c["lines"] for c in r.json()["cuts"]] == [2]
    page = server.client.get(f"/recordings/{cid}").text
    # One row stands for the part. Its lines are still on the page, folded away, and cannot start a cut.
    assert page.count('class="cutrow"') == 1 and "Cut out · 0:09 · 2 lines" in page
    assert page.count("is-cut") == 2 and page.count("data-cut-from") == 2 and "zeppelin" in page
    assert page.count("strip-cut") == 1 and "data-stale" in page
    # The point about the cut part is gone, the other two stand.
    assert "A cousin bought" not in page and "The blue crates ship" in page
    assert " style=" not in page                                         # the page carries no styles of its own

    cut_id = r.json()["cuts"][0]["id"]
    r = server.client.post(f"/web/recordings/{cid}/cuts/{cut_id}/restore", headers=PAGE)
    assert r.status_code == 200 and r.json()["cuts"] == []
    page = server.client.get(f"/recordings/{cid}").text
    assert "cutrow" not in page and page.count("data-cut-from") == 4 and "data-stale" in page

    r = server.client.post(f"/web/recordings/{cid}/again", json={"what": "points"}, headers=PAGE)
    assert r.status_code == 200 and r.json()["status"] == "queued"
    server.work()
    page = server.client.get(f"/recordings/{cid}").text
    assert "data-stale" not in page and "A cousin bought" in page


def test_the_page_actions_need_the_page(server):
    cid = made(server)
    sign_in(server)
    for path in (f"/web/recordings/{cid}/cuts", f"/web/recordings/{cid}/cuts/1/restore", f"/web/recordings/{cid}/again"):
        assert server.client.post(path, json={"what": "points"}).status_code == 403          # no header, as from another site


def test_while_a_recording_is_worked_on_the_page_offers_no_cutting(server):
    cid = made(server)
    assert cut(server, cid, from_line=2, to_line=3).status_code == 200
    r = server.client.post(f"{BASE}/recordings/{cid}/again", json={"what": "transcript"}, headers=AUTH)
    assert r.status_code == 200 and r.json()["status"] == "queued"
    sign_in(server)
    page = server.client.get(f"/recordings/{cid}").text
    assert "data-cut-from" not in page and "data-again-form" not in page and "data-cuttable" not in page
    # What was cut stays marked, and putting it back waits.
    assert page.count('class="cutrow"') == 1 and page.count("data-cut-restore") == 2 and "disabled>Put back" in page
