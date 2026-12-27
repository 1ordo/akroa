# SPDX-License-Identifier: LicenseRef-Akroa
"""Delete and forget, in every state a recording can be in.

"Gone" is checked three ways: no row in any table, no file in the sound
folder, and the removed words absent from the raw bytes of every file the
server keeps (database, journal, backups).
"""
import json
import threading
import uuid

import pytest

from app import adts as adts_mod
from conftest import AUTH, MCP_AUTH, adts, sha

MINUTE = 2813           # frames of 1024 samples at 48 kHz: 60.01 seconds
LINES = [
    {"speaker": "SPEAKER_00", "start": 1.0, "end": 10.0, "text": "alpha opening about the Falcon budget"},
    {"speaker": "SPEAKER_01", "start": 20.0, "end": 30.0, "text": "bravo zanzibar secret words"},
    {"speaker": "SPEAKER_00", "start": 40.0, "end": 50.0, "text": "charlie closing notes"},
]
SECRET = "zanzibar"
MEMORY = {"facts": [{"kind": "decision", "text": "Quokka plan was approved", "line": 2, "sensitive": "no"},
                    {"kind": "decision", "text": "Falcon budget stays flat", "line": 1, "sensitive": "no"}],
          "people": [], "words": ["Zanzibar"]}
POINTS = {"title": "Zanzibar meeting", "points": [{"text": "They spoke about zanzibar", "lines": [2]},
                                                  {"text": "Falcon budget was opened", "lines": [1]}]}
START, END = "2026-12-22T10:00:00+02:00", "2026-12-22T10:01:00+02:00"
MIDDLE = {"from": "2026-12-22T10:00:15+02:00", "to": "2026-12-22T10:00:35+02:00"}


def setup(server):
    server.speech.lines["mic.aac"] = LINES
    server.points.points = POINTS
    server.points.memory = MEMORY


def frames(server, cid, name="mic"):
    return adts_mod.scan(server.audio.path(cid, name)).frames


def tables_mentioning(server, cid):
    """Every table that still has a row for this id, tombstones aside."""
    found = []
    with server.db.tx() as t:
        for table in ("recordings", "tracks", "segments", "speakers", "points", "facts", "person_evidence"):
            if t.value(f"SELECT COUNT(*) FROM {table} WHERE client_id = ?", (cid,)):
                found.append(table)
        if t.value("SELECT COUNT(*) FROM words WHERE origin_client_id = ?", (cid,)):
            found.append("words")
        if t.value("SELECT COUNT(*) FROM recordings WHERE previous_client_id = ?", (cid,)):
            found.append("previous_client_id")
    return found


def assert_gone(server, cid, words=(SECRET, "Quokka", "alpha opening", "charlie closing")):
    assert tables_mentioning(server, cid) == []
    assert not server.audio.folder(cid).exists()
    assert server.count("lines_fts") == server.count("segments")
    for word in words:
        assert server.disk_holds(word) == [], word
    assert server.get(cid).status_code == 404
    if not words:
        return
    r = server.client.post("/mcp/", headers=MCP_AUTH, json={"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": {"name": "search", "arguments": {"query": SECRET}}})
    assert json.loads(r.json()["result"]["content"][0]["text"])["hits"] == []


def delete(server, cid):
    r = server.client.delete(f"/api/v1/recordings/{cid}", headers=AUTH)
    assert r.status_code == 204
    return r


# --- delete ------------------------------------------------------------------

def test_delete_while_receiving(server):
    mic, app = adts(100), adts(100, seed=2)
    cid, _ = server.register(tracks={"mic": mic, "app": app}, source="call")
    server.put(cid, "mic", mic)
    delete(server, cid)
    assert_gone(server, cid)
    assert server.put(cid, "app", app).status_code == 404         # the late track is refused
    assert not server.audio.folder(cid).exists()


def test_delete_while_queued(server):
    setup(server)
    cid = server.upload()
    delete(server, cid)
    assert server.work() == 0
    assert server.speech.calls == []                                # its sound was never sent anywhere
    assert_gone(server, cid)


def test_delete_while_the_speech_service_is_listening(server):
    setup(server)
    server.speech.release = threading.Event()
    cid = server.upload()
    thread = server.work_in_background()
    assert server.speech.entered.wait(10)
    delete(server, cid)
    thread.join(10)
    assert not thread.is_alive()                                    # the call was cancelled, nobody had to release it
    assert server.points.calls == []
    assert_gone(server, cid)


def test_delete_while_the_points_model_is_thinking(server):
    setup(server)
    server.points.release = threading.Event()
    cid = server.upload()
    thread = server.work_in_background()
    assert server.points.entered.wait(10)
    assert server.count("segments") == 3                            # lines were already stored
    delete(server, cid)
    thread.join(10)
    assert not thread.is_alive()
    assert_gone(server, cid)


def test_delete_even_if_the_answer_still_comes_back(server):
    """The worst case: the cancel does not land and the model's answer arrives
    after the delete. Nothing may be written for a recording that is gone."""
    setup(server)
    server.points.release = threading.Event()
    cid = server.upload()
    server.app.state.worker.cancel = lambda client_id: None         # the cancel is lost
    thread = server.work_in_background()
    assert server.points.entered.wait(10)
    delete(server, cid)
    server.points.release.set()
    thread.join(10)
    assert_gone(server, cid)


def test_delete_when_done_removes_lines_points_facts_sound_and_backups(server):
    setup(server)
    cid = server.upload(tracks={"mic": adts(MINUTE)})
    server.work()
    assert server.count("facts") == 2 and server.count("words") == 1 and server.count("points") == 2
    server.app.state.backups.make()
    assert len(server.disk_holds(SECRET)) >= 2                      # database and backup both hold it
    delete(server, cid)
    assert_gone(server, cid, words=(SECRET, "Quokka", "Zanzibar", "alpha opening", "charlie closing", "Falcon budget"))
    assert server.count("tombstones") == 1
    assert len(server.app.state.backups.list()) == 1                # one fresh backup, made after the delete


def test_delete_leaves_other_recordings_alone(server):
    setup(server)
    keep = server.upload()
    gone = server.upload(started="2026-12-22T12:00:00+02:00", ended="2026-12-22T12:01:00+02:00")
    server.work()
    delete(server, gone)
    assert server.status(keep) == "done"
    assert server.count("segments", "client_id = ?", (keep,)) == 3
    assert server.count("facts", "client_id = ?", (keep,)) == 2
    assert server.audio.path(keep, "mic").exists()


def test_a_track_in_flight_when_the_delete_lands_is_thrown_away(server):
    """The bytes of a track are half way in when the recording is deleted."""
    import asyncio
    from app import api
    data = adts(400)
    cid, _ = server.register(tracks={"mic": data})
    half = len(data) // 2
    sent = []

    async def receive():
        if not sent:
            sent.append(1)
            return {"type": "http.request", "body": data[:half], "more_body": True}
        if len(sent) == 1:
            sent.append(2)
            assert api.delete(server.app.state, cid)                # the delete lands here
            return {"type": "http.request", "body": data[half:], "more_body": False}
        return {"type": "http.disconnect"}

    answer = {}

    async def send(message):
        if message["type"] == "http.response.start":
            answer["status"] = message["status"]

    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "PUT", "scheme": "http",
             "path": f"/api/v1/recordings/{cid}/tracks/mic", "raw_path": b"", "query_string": b"", "root_path": "",
             "headers": [(b"authorization", AUTH["Authorization"].encode()), (b"x-content-sha256", sha(data).encode())],
             "client": ("127.0.0.1", 1), "server": ("test", 80)}
    asyncio.run(server.app(scope, receive, send))
    assert answer["status"] == 404
    assert not server.audio.folder(cid).exists()
    assert tables_mentioning(server, cid) == []


# --- forget ------------------------------------------------------------------

def forget(server, body=MIDDLE):
    r = server.client.post("/api/v1/forget", json=body, headers=AUTH)
    assert r.status_code == 200, r.text
    return r.json()["recordings_changed"]


def test_forget_a_stretch_of_a_finished_recording(server):
    setup(server)
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    server.work()
    server.app.state.backups.make()
    before = frames(server, cid)
    assert forget(server) == 1

    # The line inside the stretch is gone, the others stay where they were.
    assert [r["text"] for r in server.rows("SELECT text FROM segments ORDER BY idx")] == [LINES[0]["text"], LINES[2]["text"]]
    assert [r["start_ms"] for r in server.rows("SELECT start_ms FROM segments ORDER BY idx")] == [1000, 40000]
    # Twenty seconds of sound are gone from the file.
    removed = before - frames(server, cid)
    assert 936 <= removed <= 939
    assert json.loads(server.rows("SELECT cuts FROM tracks")[0]["cuts"]) == [[15000, 20000]]
    # Points and facts were made from the old lines, so they were thrown away.
    assert server.count("points") == 0 and server.count("facts") == 0 and server.count("words") == 0
    assert server.status(cid) == "queued"
    for word in (SECRET, "Quokka", "Zanzibar"):
        assert server.disk_holds(word) == [], word

    # They are made again from what is left, and the forgotten line is not shown to any model.
    calls_before = len(server.points.calls)
    server.points.points = {"title": "Budget", "points": [{"text": "Falcon budget was opened", "lines": [1]}]}
    server.points.memory = {"facts": [{"kind": "decision", "text": "Falcon budget stays flat", "line": 1, "sensitive": "no"}],
                            "people": [], "words": []}
    server.work()
    assert server.status(cid) == "done"
    assert len(server.speech.calls) == 1                            # the sound was not sent again
    for call in server.points.calls[calls_before:]:
        # Lines keep their numbers, so line 2 is simply missing.
        assert SECRET not in call["user"] and "[1] " in call["user"] and "[3] " in call["user"] and "[2]" not in call["user"]
    assert server.get(cid).json()["title"] == "Budget"
    assert server.disk_holds(SECRET) == []


def test_forget_is_safe_to_repeat(server):
    setup(server)
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    server.work()
    forget(server)
    left = frames(server, cid)
    forget(server)
    forget(server, {"from": "2026-12-22T10:00:10+02:00", "to": "2026-12-22T10:00:20+02:00"})    # overlaps the first
    assert json.loads(server.rows("SELECT cuts FROM tracks")[0]["cuts"]) == [[10000, 25000]]
    assert 233 <= left - frames(server, cid) <= 236                 # only the five new seconds went


def test_forget_covering_a_whole_recording_deletes_it(server):
    setup(server)
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    other = server.upload(started="2026-12-22T12:00:00+02:00", ended="2026-12-22T12:01:00+02:00")
    server.work()
    assert forget(server, {"from": "2026-12-22T09:55:00+02:00", "to": "2026-12-22T10:05:00+02:00"}) == 1
    assert_gone(server, cid, words=())
    assert server.status(other) == "done"


def test_forget_while_the_speech_service_is_listening(server):
    """The lines that come back were heard from sound that is now cut. They
    must not be stored. The recording is heard again from what is left."""
    setup(server)
    server.speech.release = threading.Event()
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    thread = server.work_in_background()
    assert server.speech.entered.wait(10)
    assert forget(server) == 1
    # What the speech service says the second time, in the time of the shorter file.
    server.speech.lines["mic.aac"] = [LINES[0], {"speaker": "SPEAKER_00", "start": 20.0, "end": 30.0, "text": "charlie closing notes"}]
    server.points.points = {"title": "Budget", "points": [{"text": "Falcon budget was opened", "lines": [1]}]}
    server.points.memory = {"facts": [], "people": [], "words": []}
    server.speech.release.set()
    thread.join(10)
    server.work()
    assert server.status(cid) == "done"
    assert len(server.speech.calls) == 2
    assert server.speech.sizes[1] < server.speech.sizes[0]          # the second time it got the cut file
    rows = server.rows("SELECT text, start_ms, end_ms FROM segments ORDER BY idx")
    assert [r["text"] for r in rows] == ["alpha opening about the Falcon budget", "charlie closing notes"]
    assert (rows[1]["start_ms"], rows[1]["end_ms"]) == (40000, 50000)     # mapped back to the real time
    assert server.disk_holds(SECRET) == []
    for call in server.points.calls:
        assert SECRET not in call["user"]


def test_forget_while_the_points_model_is_thinking(server):
    setup(server)
    server.points.release = threading.Event()
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    thread = server.work_in_background()
    assert server.points.entered.wait(10)
    assert forget(server) == 1
    # From here on the model is only shown what is left, so that is all it can answer about.
    server.points.points = {"title": "Budget", "points": [{"text": "Falcon budget was opened", "lines": [1]}]}
    server.points.memory = {"facts": [], "people": [], "words": []}
    server.points.release.set()                                     # the old answer, about zanzibar, arrives now
    thread.join(10)
    assert server.count("points", "text LIKE '%zanzibar%'") == 0
    assert server.disk_holds(SECRET) == [] and server.disk_holds("Quokka") == []
    server.work()
    assert server.status(cid) == "done" and server.get(cid).json()["title"] == "Budget"


def test_forget_cuts_both_tracks_of_a_call_by_their_own_offsets(server):
    mic, app = adts(MINUTE), adts(MINUTE - 469, seed=5)             # the app track starts 10 s later
    body = server.body(tracks={"mic": mic, "app": app}, source="call", started=START, ended=END)
    body["tracks"][1]["offset_ms"] = 10000
    cid = body["client_id"]
    assert server.client.post("/api/v1/recordings", json=body, headers=AUTH).status_code == 201
    server.put(cid, "mic", mic), server.put(cid, "app", app)
    server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH)
    forget(server)
    cuts = {r["name"]: json.loads(r["cuts"]) for r in server.rows("SELECT name, cuts FROM tracks")}
    assert cuts == {"mic": [[15000, 20000]], "app": [[5000, 20000]]}
    assert 936 <= MINUTE - frames(server, cid, "mic") <= 939
    assert 936 <= MINUTE - 469 - frames(server, cid, "app") <= 939


# --- late files --------------------------------------------------------------

def test_a_recording_that_arrives_after_the_forget_is_cut_on_arrival(server):
    setup(server)
    assert forget(server) == 0                                      # nothing there yet
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    assert json.loads(server.rows("SELECT cuts FROM tracks")[0]["cuts"]) == [[15000, 20000]]
    assert 936 <= MINUTE - frames(server, cid) <= 939
    server.work()
    assert server.speech.sizes[0] < MINUTE * 27 - 900 * 27          # the speech service never got the stretch


def test_a_recording_wholly_inside_a_forgotten_stretch_is_dropped_on_arrival(server):
    setup(server)
    forget(server, {"from": "2026-12-22T09:55:00+02:00", "to": "2026-12-22T10:05:00+02:00"})
    data = adts(MINUTE)
    cid, r = server.register(tracks={"mic": data}, started=START, ended=END)
    assert r.status_code == 201
    assert server.put(cid, "mic", data).status_code == 200
    r = server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH)
    # The app is told it is safe to delete its copy. That is what the owner asked for.
    # "gone" tells it there is no page to open either.
    assert r.status_code == 200 and r.json() == {"confirmed": True, "status": "done", "gone": True}
    assert_gone(server, cid, words=())
    assert server.work() == 0 and server.speech.calls == []
    assert server.client.post("/api/v1/recordings", json=server.body(cid, tracks={"mic": data}), headers=AUTH).status_code == 410


def test_a_track_that_arrives_after_the_forget_is_cut_too(server):
    mic, app = adts(MINUTE), adts(MINUTE, seed=5)
    cid, _ = server.register(tracks={"mic": mic, "app": app}, source="call", started=START, ended=END)
    server.put(cid, "mic", mic)
    assert forget(server) == 1                                      # cuts the track that is here
    assert 936 <= MINUTE - frames(server, cid, "mic") <= 939
    server.put(cid, "app", app)                                     # arrives whole
    assert frames(server, cid, "app") == MINUTE
    assert server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH).status_code == 200
    assert 936 <= MINUTE - frames(server, cid, "app") <= 939
    assert 936 <= MINUTE - frames(server, cid, "mic") <= 939       # and the first one was not cut twice


def test_sending_a_cut_track_again_does_not_bring_the_sound_back(server):
    data = adts(MINUTE)
    cid = server.upload(tracks={"mic": data}, started=START, ended=END)
    forget(server)
    assert server.put(cid, "mic", data).status_code == 200          # the app retries its upload
    assert 936 <= MINUTE - frames(server, cid) <= 939


def test_forgotten_stretches_survive_a_restart(server):
    forget(server)
    server.restart()
    cid = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    assert 936 <= MINUTE - frames(server, cid) <= 939


# --- a trimmed recording under a new id --------------------------------------

def test_a_trimmed_recording_under_a_new_id_leaves_nothing_of_the_old_one(server):
    """What the Mac app does when the owner forgets the end of a recording the
    server already has: delete the old id, forget the stretch, send the
    shorter recording as a new one."""
    setup(server)
    old = server.upload(tracks={"mic": adts(MINUTE)}, started=START, ended=END)
    server.work()
    server.app.state.backups.make()

    delete(server, old)
    forget(server, {"from": "2026-12-22T10:00:15+02:00", "to": "2026-12-22T10:10:15+02:00"})
    server.speech.lines["mic.aac"] = [LINES[0]]
    server.points.points = {"title": "Budget", "points": [{"text": "Falcon budget was opened", "lines": [1]}]}
    server.points.memory = {"facts": [], "people": [], "words": []}
    new = server.upload(tracks={"mic": adts(703, seed=8)}, started=START, ended="2026-12-22T10:00:15+02:00")
    server.work()

    assert tables_mentioning(server, old) == []
    assert not server.audio.folder(old).exists()
    for word in (SECRET, "Quokka", "Zanzibar", "charlie closing"):
        assert server.disk_holds(word) == [], word
    assert server.status(new) == "done" and frames(server, new) == 703          # the new one was not cut again
    assert server.rows("SELECT client_id FROM tombstones") == [{"client_id": old}]


def test_a_later_part_does_not_keep_the_id_of_a_deleted_part(server):
    first = server.upload()
    second = server.upload(previous=first, started="2026-12-22T10:01:00+02:00", ended="2026-12-22T10:02:00+02:00")
    assert server.rows("SELECT previous_client_id FROM recordings WHERE client_id = ?", (second,)) == [{"previous_client_id": first}]
    delete(server, first)
    assert tables_mentioning(server, first) == []


# --- sound is not kept for ever ----------------------------------------------

def test_sound_goes_after_fourteen_days_unless_kept(server):
    from app import purge
    from app.text import now_ms
    setup(server)
    old, kept, fresh = server.upload(), server.upload(), server.upload()
    server.work()
    day = 24 * 3600 * 1000
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET completed_ms = ? WHERE client_id IN (?, ?)", (now_ms() - 15 * day, old, kept))
        t.execute("UPDATE recordings SET keep_audio = 1 WHERE client_id = ?", (kept,))
        assert purge.expire_audio(t, server.audio, 14) == 1
    assert not server.audio.folder(old).exists()
    assert server.audio.path(kept, "mic").exists() and server.audio.path(fresh, "mic").exists()
    assert server.count("segments", "client_id = ?", (old,)) == 3    # the words stay
    assert server.rows("SELECT audio_deleted_ms IS NOT NULL AS gone FROM recordings WHERE client_id = ?", (old,)) == [{"gone": 1}]


def test_half_an_upload_is_not_kept_for_ever_either(server):
    from app import purge
    from app.text import now_ms
    mic, app = adts(50), adts(50, seed=2)
    cid, _ = server.register(tracks={"mic": mic, "app": app}, source="call")
    server.put(cid, "mic", mic)
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET created_ms = ?", (now_ms() - 15 * 24 * 3600 * 1000,))
        assert purge.expire_audio(t, server.audio, 14) == 1
    assert not server.audio.folder(cid).exists()
    # The app still has it and can send everything again.
    r = server.client.post("/api/v1/recordings", json=server.body(cid, tracks={"mic": mic, "app": app}, source="call"), headers=AUTH)
    assert r.status_code == 200 and r.json()["missing_tracks"] == ["mic", "app"]
    assert server.put(cid, "mic", mic).status_code == 200 and server.put(cid, "app", app).status_code == 200
    assert server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH).json()["confirmed"] is True


def test_housekeeping_expires_sound_and_makes_one_backup_a_day(server):
    from app.main import housekeeping
    server.upload()
    first = housekeeping(server.app)
    assert first == {"audio_expired": 0, "backup_made": True}
    assert housekeeping(server.app)["backup_made"] is False
    backup = server.app.state.backups.list()[0]
    assert oct(backup.stat().st_mode & 0o777) == "0o600"


def test_backups_older_than_seven_days_are_removed(server):
    import os, time
    backups = server.app.state.backups
    old = backups.make()
    os.utime(old, (time.time() - 8 * 86400,) * 2)
    time.sleep(0.01)
    new = backups.nightly()
    assert backups.list() == [new]
