# SPDX-License-Identifier: LicenseRef-Akroa
"""An app can show every recording on the server, not only the ones it sent."""
from conftest import AUTH, MCP_AUTH, adts

BASE = "/api/v1"
TALK = [
    {"speaker": "SPEAKER_00", "start": 0.0, "end": 4.0, "text": "the lighthouse keeper counts the lamps at dusk"},
    {"speaker": "SPEAKER_01", "start": 6.0, "end": 9.0, "text": "and the ferry leaves when the bell rings twice"},
]


def at(hour: int) -> dict:
    return {"started": f"2026-12-22T{hour:02d}:00:00+02:00", "ended": f"2026-12-22T{hour:02d}:05:00+02:00"}


def test_the_list_holds_every_recording_newest_first(server):
    server.speech.default = TALK
    server.points.points = {"title": "Harbour rota", "points": [{"text": "The lamps are counted at dusk.", "lines": [1]}]}
    early = server.upload(tracks={"mic": adts(300)}, **at(9))
    late = server.upload(tracks={"mic": adts(300)}, mode="private", **at(15))
    waiting, r = server.register(tracks={"mic": adts(300)}, **at(12))        # announced, its sound not sent yet
    assert r.status_code == 201
    server.work()

    got = server.client.get(f"{BASE}/recordings", headers=AUTH).json()
    assert [x["client_id"] for x in got["recordings"]] == [late, waiting, early]
    assert got["next"] is None and got["total"] == 3
    row = got["recordings"][2]
    assert row["status"] == "done" and row["mode"] == "work" and row["length_ms"] == 300_000
    assert row["speakers"] == 2 and row["points"] == 1 and row["source"] == "room"
    assert row["started_at"] == "2026-12-22T09:00:00+02:00" and row["companies"] == []
    assert got["recordings"][1]["status"] == "receiving"
    # A row says what a recording is. It holds none of its words.
    assert "lighthouse" not in str(got) and "lines" not in row

    # Private recordings are the owner's too, and can be left out or asked for alone.
    only = server.client.get(f"{BASE}/recordings?mode=private", headers=AUTH).json()["recordings"]
    assert [x["client_id"] for x in only] == [late]
    assert server.client.get(f"{BASE}/recordings?mode=secret", headers=AUTH).status_code == 400


def test_the_list_comes_a_page_at_a_time(server):
    ids = [server.upload(**at(hour)) for hour in range(8, 15)]               # seven, oldest first
    seen, cursor = [], None
    for _ in range(5):
        url = f"{BASE}/recordings?limit=3" + (f"&before={cursor}" if cursor else "")
        page = server.client.get(url, headers=AUTH).json()
        seen += [x["client_id"] for x in page["recordings"]]
        cursor = page["next"]
        if cursor is None:
            break
    assert seen == ids[::-1]                                                 # each once, newest first
    assert server.client.get(f"{BASE}/recordings?before=nonsense", headers=AUTH).status_code == 400


def test_two_recordings_that_start_together_are_both_listed(server):
    a, b = server.upload(**at(10)), server.upload(**at(10))
    first = server.client.get(f"{BASE}/recordings?limit=1", headers=AUTH).json()
    second = server.client.get(f"{BASE}/recordings?limit=1&before={first['next']}", headers=AUTH).json()
    assert {first["recordings"][0]["client_id"], second["recordings"][0]["client_id"]} == {a, b}
    assert second["next"] is None


def test_search_finds_titles_and_what_was_said(server):
    server.speech.default = TALK
    server.points.points = {"title": "Harbour rota", "points": [{"text": "The lamps are counted at dusk.", "lines": [1]}]}
    work = server.upload(tracks={"mic": adts(300)}, **at(9))
    server.work()

    found = server.client.post(f"{BASE}/search", json={"q": "ferry bell"}, headers=AUTH).json()
    assert [(x["client_id"], x["n"], x["speaker"]) for x in found["lines"]] == [(work, 2, "Speaker 2")]
    assert found["lines"][0]["start_ms"] == 6000 and "ferry" in found["lines"][0]["text"]
    assert [x["client_id"] for x in found["from"]] == [work] and found["from"][0]["title"] == "Harbour rota"
    titled = server.client.post(f"{BASE}/search", json={"q": "harbour"}, headers=AUTH).json()
    assert [x["client_id"] for x in titled["recordings"]] == [work]
    assert server.client.post(f"{BASE}/search", json={"q": "ferry", "mode": "private"}, headers=AUTH).json()["lines"] == []
    assert server.client.post(f"{BASE}/search", json={"q": "  "}, headers=AUTH).json() == {"recordings": [], "lines": [], "from": []}
    assert server.client.post(f"{BASE}/search", json={}, headers=AUTH).status_code == 400

    # A line in a part that was cut is not found.
    assert server.client.post(f"{BASE}/recordings/{work}/cuts", json={"from_line": 2, "to_line": 2}, headers=AUTH).status_code == 200
    assert server.client.post(f"{BASE}/search", json={"q": "ferry"}, headers=AUTH).json()["lines"] == []


def test_the_list_and_search_are_for_the_app_token_only(server):
    assert server.client.get(f"{BASE}/recordings").status_code == 401
    assert server.client.get(f"{BASE}/recordings", headers=MCP_AUTH).status_code == 403
    assert server.client.post(f"{BASE}/search", json={"q": "x"}).status_code == 401
