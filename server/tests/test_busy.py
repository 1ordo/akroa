# SPDX-License-Identifier: LicenseRef-Akroa
"""What the update script is told before it swaps the server."""
import time

from app import busy
from conftest import Server


def look(server, now=None):
    return busy.state(server.settings.db_path, server.settings.audio_dir, now)


def test_an_empty_server_and_a_finished_one_are_idle(tmp_path, monkeypatch, capsys):
    s = Server(tmp_path / "d")
    assert look(s) == {"uploading": 0, "processing": 0, "queued": 0}
    s.upload(mode="work")
    assert look(s)["queued"] == 1                      # complete, the worker takes it within seconds
    s.work()
    assert look(s) == {"uploading": 0, "processing": 0, "queued": 0}
    monkeypatch.setenv("AKROA_DATA_DIR", str(s.settings.data_dir))
    assert busy.main() == 0 and capsys.readouterr().out == "idle\n"
    s.db.close()


def test_an_upload_in_flight_is_busy_and_an_abandoned_one_is_not(tmp_path, monkeypatch, capsys):
    s = Server(tmp_path / "d")
    cid, r = s.register()
    assert r.status_code == 201
    assert look(s)["uploading"] == 1
    monkeypatch.setenv("AKROA_DATA_DIR", str(s.settings.data_dir))
    assert busy.main() == 3 and capsys.readouterr().out == "busy uploading=1 processing=0 queued=0\n"
    # Two hours later, with no byte since: somebody gave up.
    later = time.time() + 2 * 3600
    assert look(s, later)["uploading"] == 0
    # But bytes that arrived a minute before then mean it is still coming.
    folder = s.settings.audio_dir / cid
    folder.mkdir(parents=True, exist_ok=True)
    part = folder / ".part-mic-0"
    part.write_bytes(b"x")
    import os
    os.utime(part, (later - 60, later - 60))
    assert look(s, later)["uploading"] == 1
    s.db.close()


def test_what_waits_for_the_owner_or_for_a_retry_does_not_hold_an_update_back(tmp_path):
    s = Server(tmp_path / "d")
    s.speech.opening = [{"speaker": "0", "start": 0.0, "end": 2.0, "text": "the birthday dinner is on Friday"}]
    s.points.gate = {"call": "personal"}
    waiting = s.upload(mode="work")
    s.work()
    assert s.get(waiting).json()["status"] == "waiting"
    private = s.upload(mode="private")
    s.work()
    assert look(s) == {"uploading": 0, "processing": 0, "queued": 0}, private
    # A recording whose next try is an hour away.
    retry = s.upload(mode="private")
    with s.db.tx() as t:
        t.execute("UPDATE recordings SET status = 'queued', hold = NULL, next_attempt_ms = ? WHERE client_id = ?",
                  (int(time.time() * 1000) + 3600_000, retry))
    assert look(s)["queued"] == 0
    with s.db.tx() as t:
        t.execute("UPDATE recordings SET status = 'processing' WHERE client_id = ?", (retry,))
    assert look(s)["processing"] == 1
    s.db.close()


def test_it_cannot_write(tmp_path):
    s = Server(tmp_path / "d")
    s.upload(mode="work")
    before = s.settings.db_path.read_bytes()
    look(s)
    assert s.settings.db_path.read_bytes() == before
    s.db.close()
