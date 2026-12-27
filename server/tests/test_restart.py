# SPDX-License-Identifier: LicenseRef-Akroa
"""The server stops at a bad moment and starts again. Nothing is lost that
was confirmed, and nothing is kept that was removed."""
import threading
import uuid

from conftest import AUTH, adts, sha


def test_a_half_sent_recording_carries_on_after_a_restart(server):
    mic, app = adts(100), adts(100, seed=2)
    cid, _ = server.register(tracks={"mic": mic, "app": app}, source="call")
    server.put(cid, "mic", mic)
    server.restart()
    r = server.client.post("/api/v1/recordings", json=server.body(cid, tracks={"mic": mic, "app": app}, source="call"), headers=AUTH)
    assert r.status_code == 200 and r.json() == {"client_id": cid, "status": "receiving", "missing_tracks": ["app"]}
    assert server.audio.path(cid, "mic").read_bytes() == mic
    server.put(cid, "app", app)
    assert server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH).json() == {"confirmed": True, "status": "queued"}


def test_a_track_cut_off_by_a_crash_leaves_no_half_file(server):
    data = adts(100)
    cid, _ = server.register(tracks={"mic": data})
    part = server.audio.new_part(cid, "mic")
    part.write_bytes(data[:500])                    # the process died while writing this
    server.restart()
    assert list(server.audio.folder(cid).glob("*")) == []
    assert server.client.post(f"/api/v1/recordings/{cid}/complete", headers=AUTH).status_code == 409
    assert server.put(cid, "mic", data).status_code == 200


def test_a_confirmed_recording_is_still_there_and_gets_processed_after_a_restart(server):
    cid = server.upload()
    server.restart()
    assert server.status(cid) == "queued"
    assert server.work() == 1
    assert server.status(cid) == "done"


def test_a_recording_caught_mid_processing_is_done_again(server):
    cid = server.upload()
    stuck = server.speech.release = threading.Event()       # this call never returns: the process is killed here
    server.work_in_background()
    assert server.speech.entered.wait(10)
    assert server.status(cid) == "processing"
    server.speech.release = None
    server.restart()
    assert server.status(cid) == "queued"
    assert server.work() == 1
    assert server.status(cid) == "done"
    assert server.count("segments") == 1 and server.count("points") == 1       # once, not twice
    del stuck                                        # that call belongs to the dead process and never ends


def test_killed_between_lines_and_points_does_not_listen_twice(server):
    cid = server.upload()
    server.points.status = 503                       # lines are stored, then the points model is down
    server.work()
    assert server.status(cid) == "queued" and server.count("segments") == 1
    server.restart()
    server.points.status = 200
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET next_attempt_ms = 0")
    server.work()
    assert server.status(cid) == "done"
    assert len(server.speech.calls) == 1             # once, before the restart. Not again after it.


def test_sound_nobody_owns_is_swept_at_start(server):
    """A delete removes sound first, then the rows. If the process dies in
    between, or a folder is left by anything else, the next start removes it."""
    orphan = str(uuid.uuid4())
    path = server.audio.folder(orphan)
    path.mkdir(parents=True)
    (path / "mic.aac").write_bytes(adts(10))
    keep = server.upload()
    server.restart()
    assert not path.exists()
    assert server.audio.path(keep, "mic").exists()


def test_a_deleted_id_stays_dead_across_a_restart(server):
    data = adts(20)
    cid = server.upload(tracks={"mic": data})
    assert server.client.delete(f"/api/v1/recordings/{cid}", headers=AUTH).status_code == 204
    server.restart()
    r = server.client.post("/api/v1/recordings", json=server.body(cid, tracks={"mic": data}), headers=AUTH)
    assert r.status_code == 410


def test_memory_and_review_survive_a_restart(server):
    server.speech.lines["mic.aac"] = [{"speaker": "S0", "start": 0, "end": 1, "text": "Sara owns the launch"}]
    server.points.memory = {"facts": [{"kind": "role", "text": "Sara owns the launch", "line": 1, "person": "Sara", "sensitive": "no"}],
                            "people": [], "words": []}
    server.upload()
    server.work()
    server.restart()
    assert server.rows("SELECT name, status FROM people") == [{"name": "Sara", "status": "proposed"}]
    assert server.rows("SELECT status FROM facts") == [{"status": "held"}]


def test_the_server_refuses_to_start_with_weak_or_equal_tokens(tmp_path):
    import pytest
    from app.config import ConfigError, Settings
    from app.main import create_app
    base = dict(data_dir=tmp_path, speech_url="", speech_model="", points_url="", points_model="")
    for app_token, mcp_token in [("", ""), ("short", "x" * 40), ("a" * 40, "a" * 40), ("a" * 40, "")]:
        with pytest.raises(ConfigError):
            create_app(Settings(app_token=app_token, mcp_token=mcp_token, **base), run_worker=False)


def test_everything_on_disk_is_for_the_owner_only(server, tmp_path):
    """Other accounts on the machine cannot read the database, the sound or the copies."""
    import os, stat
    server.speech.lines["mic.aac"] = [{"speaker": "A", "start": 0, "end": 1, "text": "hello"}]
    server.upload(); server.work()
    server.app.state.backups.make()
    loose = server.data_dir / "audio" / "left-open.aac"                 # as an older version might have left it
    loose.write_bytes(b"x"); os.chmod(loose, 0o644); os.chmod(server.data_dir, 0o755)
    server.restart()
    seen = 0
    for root, folders, files in os.walk(server.data_dir):
        for name in folders + files:
            mode = stat.S_IMODE(os.stat(os.path.join(root, name)).st_mode)
            assert mode & 0o077 == 0, f"{name} is {oct(mode)}"
            seen += 1
    assert seen > 5 and stat.S_IMODE(os.stat(server.data_dir).st_mode) == 0o700
