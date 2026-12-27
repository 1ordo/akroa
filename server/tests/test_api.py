# SPDX-License-Identifier: LicenseRef-Akroa
"""API version 1 as the apps use it. docs/api.md says the same in words."""
import uuid

import pytest

from conftest import AUTH, MCP_AUTH, adts, sha

BASE = "/api/v1"


def is_error(r, status, code=None):
    assert r.status_code == status, r.text
    body = r.json()
    assert set(body) == {"error"} and set(body["error"]) == {"code", "message"}
    assert isinstance(body["error"]["code"], str) and isinstance(body["error"]["message"], str)
    if code:
        assert body["error"]["code"] == code
    return body["error"]


# --- auth and health ---------------------------------------------------------

def test_health(server):
    r = server.client.get(f"{BASE}/health", headers=AUTH)
    assert r.status_code == 200 and r.json() == {"status": "ok", "api": 1}


def test_health_needs_the_token_so_an_app_can_test_its_settings(server):
    is_error(server.client.get(f"{BASE}/health"), 401, "unauthorized")
    is_error(server.client.get(f"{BASE}/health", headers={"Authorization": "Bearer wrong"}), 401, "unauthorized")
    is_error(server.client.get(f"{BASE}/health", headers={"Authorization": "Basic abc"}), 401, "unauthorized")


def test_the_mcp_token_is_refused_by_the_api_with_403(server):
    for method, path in [("GET", "/health"), ("POST", "/recordings"), ("POST", "/forget"),
                         ("DELETE", f"/recordings/{uuid.uuid4()}")]:
        is_error(server.client.request(method, BASE + path, headers=MCP_AUTH), 403, "forbidden")


def test_every_route_needs_the_token(server):
    cid = str(uuid.uuid4())
    for method, path in [("POST", "/recordings"), ("PUT", f"/recordings/{cid}/tracks/mic"),
                         ("POST", f"/recordings/{cid}/complete"), ("GET", f"/recordings/{cid}"),
                         ("PATCH", f"/recordings/{cid}"), ("DELETE", f"/recordings/{cid}"), ("POST", "/forget")]:
        is_error(server.client.request(method, BASE + path), 401)


def test_docker_health_check_needs_no_token_and_says_nothing(server):
    r = server.client.get("/healthz")
    assert r.status_code == 200 and r.json() == {"status": "ok"}


# --- register ----------------------------------------------------------------

def test_register_new_is_201_and_known_is_200(server):
    data = adts(50)
    cid, r = server.register(tracks={"mic": data, "app": adts(60, seed=3)}, source="call",
                             apps=[{"bundle_id": "us.zoom.xos", "name": "Zoom"}])
    assert r.status_code == 201
    assert r.json() == {"client_id": cid, "status": "receiving", "missing_tracks": ["mic", "app"]}
    assert server.put(cid, "mic", data).status_code == 200
    again = server.client.post(f"{BASE}/recordings", json=server.body(cid, tracks={"mic": data, "app": adts(60, seed=3)}), headers=AUTH)
    assert again.status_code == 200
    assert again.json() == {"client_id": cid, "status": "receiving", "missing_tracks": ["app"]}


def test_registering_again_changes_nothing(server):
    cid, r = server.register(mode="private")
    assert r.status_code == 201
    r = server.client.post(f"{BASE}/recordings", json=server.body(cid, mode="work"), headers=AUTH)
    assert r.status_code == 200
    assert server.get(cid).json()["mode"] == "private"


def test_unknown_previous_client_id_is_accepted(server):
    cid, r = server.register(previous=str(uuid.uuid4()))
    assert r.status_code == 201
    # And so is leaving the key out.
    body = server.body()
    del body["previous_client_id"]
    assert server.client.post(f"{BASE}/recordings", json=body, headers=AUTH).status_code == 201


def test_upper_case_ids_are_the_same_recording(server):
    cid = str(uuid.uuid4())
    r = server.client.post(f"{BASE}/recordings", json=server.body(cid.upper()), headers=AUTH)
    assert r.status_code == 201 and r.json()["client_id"] == cid
    assert server.client.get(f"{BASE}/recordings/{cid.upper()}", headers=AUTH).json()["client_id"] == cid


def _broken(server):
    def b(**change):
        body = server.body()
        for key, value in change.items():
            if value is ...:
                del body[key]
            else:
                body[key] = value
        return body

    def track(**change):
        body = server.body()
        body["tracks"][0].update(change)
        return body

    return [
        "not an object", [], None,
        b(client_id="nope"), b(client_id=5), b(client_id=...),
        b(started_at="2026-12-22T10:00:00"), b(started_at="yesterday"), b(started_at=...),
        b(ended_at="2026-12-22T09:00:00+02:00"), b(ended_at=None),
        b(mode="secret"), b(mode=...), b(source="phone"), b(source=...),
        b(apps="zoom"), b(apps=[{"name": "Zoom"}]), b(apps=[5]),
        b(previous_client_id="nope"), b(previous_client_id=7),
        b(tracks=[]), b(tracks=...), b(tracks="mic"), b(tracks=[5]),
        track(name="video"), track(format="mp3"), track(sample_rate="48000"), track(sample_rate=0),
        track(channels=True), track(duration_ms=-1), track(offset_ms=1.5), track(bytes=-1), track(bytes="9"),
        track(sha256="abc"), track(sha256=None),
        {**server.body(), "tracks": server.body()["tracks"] * 2},
    ]


def test_a_bad_registration_is_400_never_422(server):
    for body in _broken(server):
        r = server.client.post(f"{BASE}/recordings", json=body, headers=AUTH)
        is_error(r, 400, "bad_request")
    r = server.client.post(f"{BASE}/recordings", content=b"{not json", headers={**AUTH, "Content-Type": "application/json"})
    is_error(r, 400, "bad_request")
    assert server.count("recordings") == 0


def test_a_track_larger_than_the_limit_is_413(tmp_path):
    from conftest import Server
    s = Server(tmp_path / "d", max_track_bytes=1000)
    _, r = s.register(tracks={"mic": adts(100)})
    is_error(r, 413, "too_large")
    s.db.close()


# --- tracks ------------------------------------------------------------------

def test_put_track_answers_name_bytes_sha256(server):
    data = adts(80)
    cid, _ = server.register(tracks={"mic": data})
    r = server.put(cid, "mic", data)
    assert r.status_code == 200 and r.json() == {"name": "mic", "bytes": len(data), "sha256": sha(data)}
    assert server.audio.path(cid, "mic").read_bytes() == data


def test_422_compares_the_bytes_with_the_header_and_with_the_registered_hash(server):
    data, other = adts(80), adts(80, seed=9)
    cid, _ = server.register(tracks={"mic": data})
    # 1. The right bytes, a wrong header.
    e = is_error(server.put(cid, "mic", data, header=sha(other)), 422, "hash_mismatch")
    assert "X-Content-SHA256" in e["message"]
    # 2. Other bytes with a header that matches them, but not what was registered.
    e = is_error(server.put(cid, "mic", other), 422, "hash_mismatch")
    assert "registered" in e["message"]
    # 3. A different size.
    is_error(server.put(cid, "mic", data[:-27], header=sha(data)), 422, "hash_mismatch")
    is_error(server.put(cid, "mic", data + b"x", header=sha(data)), 422, "hash_mismatch")
    # Nothing was kept from any of them.
    assert not server.audio.path(cid, "mic").exists()
    assert list(server.audio.folder(cid).glob(".part-*")) == []
    assert server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH).status_code == 409
    # The right bytes still go through afterwards.
    assert server.put(cid, "mic", data).status_code == 200


def test_put_track_other_refusals(server):
    data = adts(10)
    cid, _ = server.register(tracks={"mic": data})
    r = server.client.put(f"{BASE}/recordings/{cid}/tracks/mic", content=data, headers=AUTH)
    is_error(r, 400, "bad_request")                                             # no X-Content-SHA256
    is_error(server.put(cid, "mic", data, header="zz"), 400, "bad_request")
    is_error(server.put(cid, "app", data), 404, "not_found")                    # a track that was not registered
    is_error(server.put(cid, "video", data), 404, "not_found")
    is_error(server.put(str(uuid.uuid4()), "mic", data), 404, "not_found")
    is_error(server.put("not-a-uuid", "mic", data), 404, "not_found")


def test_sending_a_track_twice_is_fine(server):
    data = adts(40)
    cid, _ = server.register(tracks={"mic": data})
    assert server.put(cid, "mic", data).status_code == 200
    assert server.put(cid, "mic", data).json() == {"name": "mic", "bytes": len(data), "sha256": sha(data)}
    assert server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH).status_code == 200
    assert server.put(cid, "mic", data).status_code == 200      # also after complete


def test_header_may_be_upper_case(server):
    data = adts(10)
    cid, _ = server.register(tracks={"mic": data})
    assert server.put(cid, "mic", data, header=sha(data).upper()).status_code == 200


# --- complete ----------------------------------------------------------------

def test_complete_is_409_until_every_track_is_there_and_can_be_repeated(server):
    mic, app = adts(30), adts(30, seed=4)
    cid, _ = server.register(tracks={"mic": mic, "app": app}, source="call")
    r = server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH)
    assert r.status_code == 409 and r.json() == {"confirmed": False, "missing_tracks": ["mic", "app"]}
    server.put(cid, "app", app)
    r = server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH)
    assert r.status_code == 409 and r.json() == {"confirmed": False, "missing_tracks": ["mic"]}
    assert server.status(cid) == "receiving"
    server.put(cid, "mic", mic)
    r = server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH)
    assert r.status_code == 200 and r.json() == {"confirmed": True, "status": "queued"}
    server.work()
    r = server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH)
    assert r.status_code == 200 and r.json() == {"confirmed": True, "status": "done"}
    is_error(server.client.post(f"{BASE}/recordings/{uuid.uuid4()}/complete", headers=AUTH), 404, "not_found")


# --- one recording -----------------------------------------------------------

@pytest.mark.private_full
def test_get_shape_and_error_is_a_string_or_null(server):
    cid = server.upload(mode="private")
    assert server.get(cid).json() == {"client_id": cid, "status": "queued", "reason": None, "mode": "private",
                                      "title": None, "error": None}
    server.speech.status = 400
    server.work()
    body = server.get(cid).json()
    assert body["status"] == "failed" and isinstance(body["error"], str) and body["error"]
    is_error(server.get(str(uuid.uuid4())), 404, "not_found")
    is_error(server.get("abc"), 404, "not_found")


@pytest.mark.private_full
def test_result_gives_the_app_the_lines_and_points_of_its_own_recording(server):
    cid = server.upload(mode="private")
    url = f"{BASE}/recordings/{cid}/result"
    assert server.client.get(url, headers=AUTH).json() == {
        "client_id": cid, "status": "queued", "reason": None, "mode": "private", "title": None, "error": None,
        "lines": [], "points": [], "companies": [], "speakers": [],
        "cuts": [], "points_stale": False, "language": None, "speaker_counts": {}, "length_ms": 60000}
    server.work()
    body = server.client.get(url, headers=AUTH).json()
    assert body["status"] == "done" and body["title"] == "Test meeting"
    assert body["lines"] == [{"n": 1, "start_ms": 0, "end_ms": 1000, "speaker": "Speaker 1", "label": "mic:SPEAKER_00",
                              "text": "hello from the test", "failed": False}]
    point = server.rows("SELECT id FROM points")[0]["id"]
    assert body["points"] == [{"id": point, "text": "They said hello", "lines": [1], "company_id": None, "company": None,
                               "company_manual": False}]
    assert body["companies"] == []
    assert body["speakers"] == [{"label": "mic:SPEAKER_00", "name": "Speaker 1", "person_id": None, "me": False, "match": None,
                                 "guess": None, "remembered": False}]
    is_error(server.client.get(url), 401, "unauthorized")
    is_error(server.client.get(url, headers=MCP_AUTH), 403, "forbidden")          # Claude's token never reads through this door
    is_error(server.client.get(f"{BASE}/recordings/{uuid.uuid4()}/result", headers=AUTH), 404, "not_found")
    server.client.delete(f"{BASE}/recordings/{cid}", headers=AUTH)
    is_error(server.client.get(url, headers=AUTH), 404, "not_found")


def test_patch_mode(server):
    cid = server.upload(mode="private")
    r = server.client.patch(f"{BASE}/recordings/{cid}", json={"mode": "work"}, headers=AUTH)
    assert r.status_code == 200 and r.json()["mode"] == "work" and set(r.json()) == {"client_id", "status", "reason", "mode", "title", "error"}
    for bad in [{"mode": "public"}, {}, {"mode": None}, [], "work"]:
        is_error(server.client.patch(f"{BASE}/recordings/{cid}", json=bad, headers=AUTH), 400, "bad_request")
    is_error(server.client.patch(f"{BASE}/recordings/{uuid.uuid4()}", json={"mode": "work"}, headers=AUTH), 404)


def test_delete_is_204_then_404_and_the_id_stays_dead(server):
    data = adts(20)
    cid = server.upload(tracks={"mic": data})
    r = server.client.delete(f"{BASE}/recordings/{cid}", headers=AUTH)
    assert r.status_code == 204 and r.content == b""
    is_error(server.client.delete(f"{BASE}/recordings/{cid}", headers=AUTH), 404, "not_found")
    is_error(server.client.delete(f"{BASE}/recordings/{uuid.uuid4()}", headers=AUTH), 404, "not_found")
    is_error(server.get(cid), 404)
    is_error(server.put(cid, "mic", data), 404)
    is_error(server.client.post(f"{BASE}/recordings/{cid}/complete", headers=AUTH), 404)
    # An app that still holds the recording cannot bring it back.
    r = server.client.post(f"{BASE}/recordings", json=server.body(cid, tracks={"mic": data}), headers=AUTH)
    is_error(r, 410, "deleted")
    assert server.count("recordings") == 0


# --- forget ------------------------------------------------------------------

def test_forget_answers_how_many_recordings_changed(server):
    server.upload(started="2026-12-22T10:00:00+02:00", ended="2026-12-22T10:01:00+02:00")
    server.upload(started="2026-12-22T11:00:00+02:00", ended="2026-12-22T11:01:00+02:00")
    r = server.client.post(f"{BASE}/forget", json={"from": "2026-12-22T09:50:30+02:00", "to": "2026-12-22T10:00:30+02:00"}, headers=AUTH)
    assert r.status_code == 200 and r.json() == {"recordings_changed": 1}
    r = server.client.post(f"{BASE}/forget", json={"from": "2026-12-22T12:00:00+02:00", "to": "2026-12-22T12:10:00+02:00"}, headers=AUTH)
    assert r.json() == {"recordings_changed": 0}


@pytest.mark.parametrize("body", [
    {}, [], {"from": "2026-12-22T10:00:00Z"}, {"from": "x", "to": "y"},
    {"from": "2026-12-22T10:00:00", "to": "2026-12-22T10:10:00"},
    {"from": "2026-12-22T10:10:00Z", "to": "2026-12-22T10:00:00Z"},
    {"from": "2026-12-22T10:00:00Z", "to": "2026-12-22T10:00:00Z"},
])
def test_forget_refuses_a_bad_stretch(server, body):
    is_error(server.client.post(f"{BASE}/forget", json=body, headers=AUTH), 400, "bad_request")


def test_forget_refuses_more_than_a_day(server):
    r = server.client.post(f"{BASE}/forget", json={"from": "2026-12-01T10:00:00Z", "to": "2026-12-22T10:00:00Z"}, headers=AUTH)
    is_error(r, 400, "window_too_long")


# --- errors ------------------------------------------------------------------

def test_unknown_routes_and_methods_use_the_error_shape(server):
    is_error(server.client.get(f"{BASE}/nothing", headers=AUTH), 404, "not_found")
    is_error(server.client.put(f"{BASE}/health", headers=AUTH), 405, "method_not_allowed")


def test_a_crash_is_a_500_in_the_error_shape(server, monkeypatch):
    from app import api
    monkeypatch.setattr(api, "view", lambda row: 1 / 0)
    cid = server.upload()
    is_error(server.get(cid), 500, "internal")


# --- size of a request ---------------------------------------------------------

def test_a_large_body_is_refused_before_the_token_is_checked(server):
    big = b"x" * (1024**2 + 1)
    for path, headers in (("/api/v1/recordings", {}), ("/api/v1/recordings", AUTH), ("/mcp/", {}), ("/login", {}),
                          ("/search", {}), ("/web/pair-code", {})):
        r = server.client.post(path, content=big, headers=headers)
        assert r.status_code == 413 and r.json()["error"]["code"] == "too_large", path

    def chunks():
        for _ in range(40):
            yield b"x" * 65536

    # No declared size: counted as it arrives, and cut off.
    assert server.client.post("/api/v1/recordings", content=chunks(), headers=AUTH).status_code == 413
    assert server.client.post("/api/v1/recordings", content=b"{}" * 100, headers={"Content-Length": "abc"}).status_code in (400, 413)


def test_a_track_may_still_be_larger_than_other_requests(server):
    sound = adts(60000)                                           # about 1.6 MB of made-up frames
    assert len(sound) > 1024**2
    cid = server.upload(tracks={"mic": sound})
    assert server.client.get(f"/api/v1/recordings/{cid}", headers=AUTH).json()["status"] != "receiving"
    # Without the token the sound is refused before a byte of it is read.
    r = server.client.put(f"/api/v1/recordings/{cid}/tracks/mic", content=sound)
    assert r.status_code == 401
