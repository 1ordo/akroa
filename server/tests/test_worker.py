# SPDX-License-Identifier: LicenseRef-Akroa
"""The worker: two tracks, failed turns, retries, points, Slack."""
import json

import pytest

from app import memory
from conftest import AUTH, Server, adts


def retry_now(server):
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET next_attempt_ms = 0 WHERE status = 'queued'")


def call(server, **kw):
    mic, app = adts(300), adts(300, seed=4)
    body = server.body(tracks={"mic": mic, "app": app}, source="call", **kw)
    body["tracks"][1]["offset_ms"] = 500
    cid = body["client_id"]
    assert server.client.post("/api/v1/recordings", json=body, headers=AUTH).status_code == 201
    server.put(cid, "mic", mic), server.put(cid, "app", app)
    assert server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH).status_code == 200
    return cid


def test_on_a_call_the_microphone_is_me_and_the_app_track_is_split_by_speaker(server):
    server.speech.lines["mic.aac"] = [{"speaker": "SPEAKER_07", "start": 2.0, "end": 3.0, "text": "I can do Monday"},
                                      {"speaker": "SPEAKER_03", "start": 6.0, "end": 7.0, "text": "fine by me"}]
    server.speech.lines["app.aac"] = [{"speaker": "SPEAKER_00", "start": 0.0, "end": 1.0, "text": "can you do Monday"},
                                      {"speaker": "SPEAKER_01", "start": 3.0, "end": 4.0, "text": "or Tuesday"}]
    cid = call(server)
    server.work()
    asked = {c["file"]: c["params"] for c in server.speech.calls}
    assert asked["mic.aac"]["diarize"] == "false" and asked["app.aac"]["diarize"] == "true"
    assert asked["mic.aac"]["model"] == "qwen3-asr"
    rows = server.rows("SELECT idx, track, speaker, start_ms, end_ms, text FROM segments ORDER BY idx")
    assert [(r["speaker"], r["start_ms"], r["text"]) for r in rows] == [
        ("app:SPEAKER_00", 500, "can you do Monday"),       # the app track started half a second late
        ("me", 2000, "I can do Monday"),
        ("app:SPEAKER_01", 3500, "or Tuesday"),
        ("me", 6000, "fine by me"),                          # whatever label the microphone got, it is me
    ]
    user = server.points.asked("points")[0]["user"]
    assert "[1] Speaker 1: can you do Monday" in user and "[2] Me: I can do Monday" in user and "[3] Speaker 2: or Tuesday" in user


def test_in_a_room_the_one_track_is_split_by_speaker(server):
    cid = server.upload(source="room")
    server.work()
    assert server.speech.calls[0]["params"]["diarize"] == "true"
    assert server.rows("SELECT speaker FROM segments") == [{"speaker": "mic:SPEAKER_00"}]


def test_taught_words_and_approved_names_are_sent_as_hints_and_nothing_else(server):
    with server.db.tx() as t:
        memory.add_word(t, "NorthPine")
        memory.add_person(t, "Mona Zidan")
        t.execute("INSERT INTO people(name, name_key, status, origin, created_ms) VALUES('Hidden Person', 'hidden person', 'proposed', 'recording', 0)")
        t.execute("INSERT INTO words(word, word_key, status, created_ms) VALUES('Unapproved', 'unapproved', 'proposed', 0)")
    server.upload()
    server.work()
    assert server.speech.calls[0]["params"]["hotwords"] == "Mona Zidan, NorthPine"
    assert "Mona Zidan, NorthPine" in server.points.calls[0]["user"]
    for c in server.points.calls:
        assert "Hidden Person" not in c["user"] and "Unapproved" not in c["user"]


def test_a_turn_the_speech_model_failed_on_is_kept_as_a_gap_not_as_words(server):
    server.speech.lines["mic.aac"] = [
        {"speaker": "S0", "start": 0.0, "end": 1.0, "text": "first line"},
        {"speaker": "S0", "start": 1.0, "end": 2.0, "text": "[ERROR: backend timed out]"},
        {"speaker": "S0", "start": 2.0, "end": 3.0, "text": "third line"},
    ]
    server.points.points = {"title": "T", "points": [{"text": "about the gap", "lines": [2]}, {"text": "about the end", "lines": [3]}]}
    cid = server.upload()
    server.work()
    assert [r["failed"] for r in server.rows("SELECT failed FROM segments ORDER BY idx")] == [0, 1, 0]
    assert server.count("lines_fts") == 2                                    # the error text is not searchable
    assert "ERROR" not in server.points.calls[0]["user"] and "[2]" not in server.points.calls[0]["user"]
    assert server.rows("SELECT text FROM points") == [{"text": "about the end"}]   # a point cannot cite the gap
    r = server.client.post("/mcp/", headers={"Authorization": "Bearer mcp-token-for-tests-fedcba9876543210"}, json={
        "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "get_transcript", "arguments": {"id": cid}}})
    lines = json.loads(r.json()["result"]["content"][0]["text"])["lines"]
    assert lines[1]["text"] == "(this part could not be transcribed)"


def test_a_point_must_name_a_line_that_exists(server):
    server.points.points = {"title": "  A   title  ", "points": [
        {"text": "good", "lines": [1]}, {"text": "no lines"}, {"text": "bad line", "lines": [9]},
        {"text": "wrong type", "lines": "1"}, {"text": "", "lines": [1]}, {"text": 5, "lines": [1]},
        {"text": "mixed", "lines": [1, 44, "x", True]}, "junk", None]}
    cid = server.upload()
    server.work()
    assert [r["text"] for r in server.rows("SELECT text FROM points ORDER BY idx")] == ["good", "mixed"]
    assert server.get(cid).json()["title"] == "A title"


def test_a_recording_with_no_speech_is_done_without_asking_any_model(server):
    server.speech.lines["mic.aac"] = []
    cid = server.upload()
    server.work()
    assert server.get(cid).json() == {"client_id": cid, "status": "done", "reason": None, "mode": "work", "title": None, "error": None}
    assert server.points.calls == []


def test_speech_down_is_retried_later_and_then_gives_up(server):
    server.speech.status = 503
    cid = server.upload()
    assert server.work() == 1
    body = server.get(cid).json()
    assert body["status"] == "queued" and "503" in body["error"]
    assert server.work() == 0                                               # not before its time
    for _ in range(4):
        retry_now(server)
        server.work()
    body = server.get(cid).json()
    assert body["status"] == "failed" and "503" in body["error"]
    assert len(server.speech.calls) == 5
    retry_now(server)
    assert server.work() == 0                                               # failed stays failed


def test_speech_recovers(server):
    server.speech.status = 500
    cid = server.upload()
    server.work()
    server.speech.status = 200
    retry_now(server)
    server.work()
    assert server.get(cid).json()["status"] == "done" and server.get(cid).json()["error"] is None


def test_a_file_the_speech_service_refuses_fails_at_once(server):
    server.speech.status = 400
    cid = server.upload()
    server.work()
    assert server.status(cid) == "failed" and len(server.speech.calls) == 1


def test_points_model_down_ends_as_done_with_a_note_and_the_lines_are_kept(server):
    server.points.status = 500
    cid = server.upload()
    for _ in range(6):
        server.work()
        retry_now(server)
    body = server.get(cid).json()
    assert body["status"] == "done" and body["error"].startswith("The points could not be made")
    assert server.count("segments") == 1 and len(server.speech.calls) == 1


def test_one_recording_at_a_time_oldest_first(server):
    a = server.upload(started="2026-12-22T10:00:00+02:00", ended="2026-12-22T10:01:00+02:00")
    b = server.upload(started="2026-12-22T11:00:00+02:00", ended="2026-12-22T11:01:00+02:00")
    assert server.work(limit=1) == 1
    assert (server.status(a), server.status(b)) == ("done", "queued")


def test_the_points_answer_may_come_wrapped_in_thinking_or_fences(server):
    server.points.raw["points"] = '<think>the user said { "title": 1 }</think>\n```json\n{"title": "Wrapped", "points": [{"text": "ok", "lines": [1]}]}\n```'
    cid = server.upload()
    server.work()
    assert server.get(cid).json()["title"] == "Wrapped"


# --- Slack -------------------------------------------------------------------

def test_with_no_webhook_nothing_is_ever_posted(server):
    assert server.settings.slack_webhook_url == ""
    server.upload()
    server.work()
    assert server.slack_posts == []


def test_with_a_webhook_a_work_recording_is_posted_once(tmp_path):
    s = Server(tmp_path / "d", slack_webhook_url="https://hooks.slack.test/T/B/x")
    cid = s.upload()
    s.work()
    assert s.slack_posts == [{"text": "*Test meeting*\n• They said hello"}]
    # Made Private and Work again: memory is redone, Slack is not posted twice.
    s.client.patch(f"/api/v1/recordings/{cid}", json={"mode": "private"}, headers=AUTH)
    s.client.patch(f"/api/v1/recordings/{cid}", json={"mode": "work"}, headers=AUTH)
    s.work()
    assert len(s.slack_posts) == 1
    s.db.close()


# --- a call heard twice, and a long meeting -----------------------------------

def test_on_a_call_what_the_microphone_repeats_from_the_call_is_not_kept(server):
    """The call comes out of the speakers and the microphone hears it. Its
    words are in the call track already, and better."""
    server.speech.splitter = "nemotron"
    server.speech.lines["app.aac"] = [
        {"speaker": "SPEAKER_00", "start": 1.0, "end": 7.0, "text": "The delivery moves to Thursday and the invoice goes out next week."},
        {"speaker": "SPEAKER_00", "start": 12.0, "end": 18.0, "text": "The warehouse can hold the pallets until Friday morning at the latest."},
        {"speaker": "SPEAKER_00", "start": 24.0, "end": 30.0, "text": "Please send me the signed copy before the end of the day."}]
    server.speech.lines["mic.aac"] = [
        {"speaker": "SPEAKER_01", "start": 1.7, "end": 7.6, "text": "The delivery moves to Thursday and the invoice goes at next week."},
        {"speaker": "SPEAKER_00", "start": 8.5, "end": 10.5, "text": "Thursday works for us."},
        {"speaker": "SPEAKER_01", "start": 12.7, "end": 18.6, "text": "The warehouse can hold the palettes until Friday morning at the latest."},
        {"speaker": "SPEAKER_01", "start": 24.7, "end": 30.6, "text": "Please send me the signed copy before the end of the day."}]
    call(server)
    server.work()
    rows = server.rows("SELECT track, text FROM segments ORDER BY idx")
    assert [r["track"] for r in rows] == ["app", "mic", "app", "app"]
    assert rows[1]["text"] == "Thursday works for us."
    user = server.points.asked("points")[0]["user"]
    assert user.count("the signed copy") == 1 and "palettes" not in user


def long_talk(parts: int = 3, each: int = 9000) -> list[dict]:
    """Lines long enough that the points model must be asked in several parts."""
    return [{"speaker": "SPEAKER_00", "start": i * 60.0, "end": i * 60.0 + 50, "text": f"part {i} " + ("word " * (each // 5))}
            for i in range(parts * 3)]


def test_a_long_meeting_gets_one_list_of_points_made_from_all_its_parts(server):
    server.speech.default = long_talk()
    server.points.points = {"title": "First part", "points": [{"text": "a thing from one part", "lines": [1]},
                                                              {"text": "small talk", "lines": [2]}]}
    server.points.merged = {"title": "The whole meeting", "points": [
        {"text": "the thing, said once", "lines": [1]},
        {"text": "cites a line no part cited", "lines": [9]},
        {"text": "cites a line that does not exist", "lines": [400]}]}
    cid = server.upload()
    server.work()
    parts, merges = server.points.asked("points"), server.points.asked("merge")
    assert len(parts) >= 2 and len(merges) == 1
    assert "one part of a longer conversation" in parts[0]["system"]
    assert "a thing from one part" in merges[0]["user"] and "word word word" not in merges[0]["user"]
    assert server.get(cid).json()["title"] == "The whole meeting"
    assert [r["text"] for r in server.rows("SELECT text FROM points ORDER BY idx")] == ["the thing, said once"]


def test_when_the_parts_cannot_be_put_together_their_points_are_kept_as_they_are(server):
    server.speech.default = long_talk()
    server.points.points = {"title": "First part", "points": [{"text": "from a part", "lines": [1]}]}
    server.points.raw["merge"] = "not json at all"
    cid = server.upload()
    server.work()
    assert server.status(cid) == "done" and server.get(cid).json()["title"] == "First part"
    assert {r["text"] for r in server.rows("SELECT text FROM points")} == {"from a part"}


def test_a_short_meeting_is_asked_once_as_before(server):
    server.upload()
    server.work()
    assert len(server.points.asked("points")) == 1 and server.points.asked("merge") == []
    assert "one part of a longer conversation" not in server.points.asked("points")[0]["system"]


def test_a_name_given_to_a_voice_later_replaces_its_number_in_the_points(server):
    server.speech.default = [{"speaker": "SPEAKER_00", "start": 0.0, "end": 4.0, "text": "I will send the offer on Monday"},
                             {"speaker": "SPEAKER_01", "start": 5.0, "end": 9.0, "text": "and I will check the price list"}]
    server.points.points = {"title": "Speaker 1 and Speaker 2 plan the week", "points": [
        {"text": "Speaker 1 will send the offer on Monday.", "lines": [1]},
        {"text": "Speaker 2 checks the price list, as Speaker 1 asked. Speaker 12 is nobody.", "lines": [2]}]}
    server.points.memory = {"facts": [{"kind": "promise", "text": "Speaker 2 checks the price list for Speaker 1", "line": 2, "sensitive": "no"}],
                            "people": [], "words": []}
    cid = server.upload()
    server.work()
    r = server.client.put(f"/api/v1/recordings/{cid}/speakers/mic:SPEAKER_01", json={"name": "Dana"}, headers=AUTH)
    assert r.status_code == 200
    # What memory keeps was written from the same lines, so it follows as well.
    assert [x["text"] for x in server.rows("SELECT text FROM facts")] == ["Dana checks the price list for Speaker 1"]
    assert [x["text"] for x in server.rows("SELECT text FROM points ORDER BY idx")] == [
        "Speaker 1 will send the offer on Monday.",
        "Dana checks the price list, as Speaker 1 asked. Speaker 12 is nobody."]
    assert server.get(cid).json()["title"] == "Speaker 1 and Dana plan the week"
    # A second name, and the first one changed: both follow.
    server.client.put(f"/api/v1/recordings/{cid}/speakers/mic:SPEAKER_00", json={"name": "Lina"}, headers=AUTH)
    server.client.put(f"/api/v1/recordings/{cid}/speakers/mic:SPEAKER_01", json={"name": "Dana K"}, headers=AUTH)
    assert server.get(cid).json()["title"] == "Lina and Dana K plan the week"
    assert server.rows("SELECT text FROM points ORDER BY idx")[0]["text"] == "Lina will send the offer on Monday."


def test_the_languages_of_the_owners_meetings_go_to_the_speech_service(tmp_path):
    from app.config import ConfigError, from_env
    base = {"AKROA_APP_TOKEN": "a" * 32, "AKROA_MCP_TOKEN": "b" * 32}
    assert from_env(base).languages == ()
    assert from_env(base | {"LANGUAGES": " AR, en ,"}).languages == ("ar", "en")
    for bad in ("arabic and english", "a", "ar;en", "ar,e1"):
        with pytest.raises(ConfigError):
            from_env(base | {"LANGUAGES": bad}).validate()
    s = Server(tmp_path / "data", languages=("ar", "en"))
    try:
        s.upload()
        s.work()
        assert s.speech.calls[0]["params"]["languages"] == "ar,en"
        assert "languages" not in s.speech.openings[0]["params"]       # the opening check stays as it was
    finally:
        s.db.close()


def test_without_a_list_of_languages_none_is_sent(server):
    server.upload()
    server.work()
    assert "languages" not in server.speech.calls[0]["params"]


def test_numbers_that_move_when_a_voice_is_the_owner_move_in_the_points_too(server):
    """Speaker 1 turns out to be the owner, so the old Speaker 2 is now
    Speaker 1. The points must not hand one person's words to the other."""
    server.speech.default = [{"speaker": "SPEAKER_00", "start": 0.0, "end": 4.0, "text": "I will send the offer on Monday"},
                             {"speaker": "SPEAKER_01", "start": 5.0, "end": 9.0, "text": "and I will check the price list"}]
    server.points.points = {"title": "The week", "points": [
        {"text": "Speaker 1 sends the offer and Speaker 2 checks the prices.", "lines": [1, 2]}]}
    cid = server.upload()
    server.work()
    r = server.client.put(f"/api/v1/recordings/{cid}/speakers/mic:SPEAKER_00", json={"me": True, "remember": False}, headers=AUTH)
    assert r.status_code == 200
    names = {s["label"]: s["name"] for s in r.json()["speakers"]}
    assert names["mic:SPEAKER_01"] == "Speaker 1"
    text = server.rows("SELECT text FROM points")[0]["text"]
    assert text.endswith("and Speaker 1 checks the prices.") and "Speaker 2" not in text


def test_points_made_before_names_were_kept_are_left_alone(server):
    server.speech.default = [{"speaker": "SPEAKER_00", "start": 0.0, "end": 4.0, "text": "hello there everyone"}]
    server.points.points = {"title": "Old", "points": [{"text": "Speaker 1 said hello.", "lines": [1]}]}
    cid = server.upload()
    server.work()
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET point_names = NULL")
    server.client.put(f"/api/v1/recordings/{cid}/speakers/mic:SPEAKER_00", json={"name": "Dana"}, headers=AUTH)
    assert server.rows("SELECT text FROM points")[0]["text"] == "Speaker 1 said hello."
