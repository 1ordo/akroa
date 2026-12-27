# SPDX-License-Identifier: LicenseRef-Akroa
"""The copy in a bucket: it holds what this machine holds and nothing more."""
import datetime as dt
import hashlib
import json
import re
from urllib.parse import unquote

import httpx
import pytest

from app import offsite
from conftest import APP_TOKEN, Server, adts

X = {"X-Requested-With": "akroa"}
KEYS = {"access_key": "AKIDEXAMPLE", "secret_key": "s3cr3t-of-the-bucket"}
FORM = {"endpoint": "https://s3.example.com", "bucket": "box", "region": "", "prefix": "rec", **KEYS, "sound": False}


class FakeS3:
    """A bucket in memory. It refuses a request whose signature it cannot
    reproduce from the secret, and a body that is not what was signed."""

    def __init__(self, secret=KEYS["secret_key"], page=1000):
        self.objects: dict[str, bytes] = {}
        self.secret, self.page, self.calls, self.down = secret, page, [], False

    def __call__(self, request: httpx.Request) -> httpx.Response:
        if self.down:
            raise httpx.ConnectError("no route")
        body = request.read()
        auth = request.headers["authorization"]
        access = re.search(r"Credential=([^/]+)/", auth).group(1)
        region = re.search(r"Credential=[^/]+/\d+/([^/]+)/s3", auth).group(1)
        signed = re.search(r"SignedHeaders=([^,]+)", auth).group(1).split(";")
        assert {"host", "x-amz-content-sha256", "x-amz-date"} <= set(signed)
        if request.headers["x-amz-content-sha256"] != hashlib.sha256(body).hexdigest():
            return self.error(400, "XAmzContentSHA256Mismatch")
        path = unquote(request.url.raw_path.decode().split("?")[0])
        query = dict(request.url.params)
        when = dt.datetime.strptime(request.headers["x-amz-date"], "%Y%m%dT%H%M%SZ").replace(tzinfo=dt.timezone.utc)
        again = offsite.sign(request.method, request.headers["host"], path, query, {},
                             request.headers["x-amz-content-sha256"], access, self.secret, region, when)
        if again["Authorization"] != auth:
            return self.error(403, "SignatureDoesNotMatch")
        assert path.startswith("/box/")
        key = path[len("/box/"):]
        self.calls.append((request.method, key or query.get("prefix", "")))
        if request.method == "PUT":
            self.objects[key] = body
            return httpx.Response(200)
        if request.method == "DELETE":
            self.objects.pop(key, None)
            return httpx.Response(204)
        keys = sorted(k for k in self.objects if k.startswith(query["prefix"]))
        start = int(query.get("continuation-token", "0"))
        chunk, more = keys[start:start + self.page], start + self.page < len(keys)
        items = "".join(f"<Contents><Key>{k}</Key><LastModified>2099-01-01T00:00:00.000Z</LastModified>"
                        f"<Size>{len(self.objects[k])}</Size></Contents>" for k in chunk)
        tail = f"<NextContinuationToken>{start + self.page}</NextContinuationToken>" if more else ""
        return httpx.Response(200, text='<?xml version="1.0"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                                        f"<IsTruncated>{'true' if more else 'false'}</IsTruncated>{items}{tail}</ListBucketResult>")

    @staticmethod
    def error(status, code):
        return httpx.Response(status, text=f"<Error><Code>{code}</Code><Message>no</Message></Error>")


@pytest.fixture
def linked(tmp_path):
    s3 = FakeS3()
    server = Server(tmp_path / "d")
    server.app.state.mirror.transport = httpx.MockTransport(s3)
    server.client.post("/login", data={"token": APP_TOKEN})
    server.s3 = s3
    server.link = lambda **kw: server.client.post("/web/storage", json={**FORM, **kw}, headers=X)
    yield server
    server.db.close()


def names(s3, part):
    return sorted(k.split("/", 2)[2] for k in s3.objects if k.startswith(f"rec/{part}/"))


# --- the signature ------------------------------------------------------------

AWS = dict(access_key="AKIAIOSFODNN7EXAMPLE", secret_key="wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region="us-east-1",
           now=dt.datetime(2013, 5, 24, tzinfo=dt.timezone.utc))


def test_the_signature_is_the_one_in_amazons_own_worked_examples():
    """From "Signature Calculations for the Authorization Header" in the S3
    API reference: a list call, and a ranged read."""
    listing = offsite.sign("GET", "examplebucket.s3.amazonaws.com", "/", {"max-keys": "2", "prefix": "J"}, {},
                           offsite.EMPTY_HASH, **AWS)
    assert listing["Authorization"].endswith("Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")
    ranged = offsite.sign("GET", "examplebucket.s3.amazonaws.com", "/test.txt", {}, {"Range": "bytes=0-9"},
                          offsite.EMPTY_HASH, **AWS)
    assert ranged["Authorization"] == (
        "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,"
        "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date,"
        "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")


# --- linking -----------------------------------------------------------------

def test_a_bucket_is_linked_only_after_its_key_was_tried(linked):
    assert linked.link().status_code == 200
    # The try wrote, listed and removed one file, in the folder and nowhere else.
    probe = [c for c in linked.s3.calls[:3]]
    assert [m for m, _ in probe] == ["PUT", "GET", "DELETE"] and all(k.startswith("rec/.link-check-") for _, k in probe)
    saved = json.loads(linked.settings.offsite_file.read_text())
    assert saved["prefix"] == "rec/" and saved["region"] == "us-east-1" and saved["secret_key"] == KEYS["secret_key"]
    assert oct(linked.settings.offsite_file.stat().st_mode)[-3:] == "600"
    # The first copy followed at once: the newest database copy is there.
    assert names(linked.s3, "backups") == sorted(p.name for p in linked.app.state.backups.list()) != []


def test_a_wrong_key_links_nothing_and_says_why(linked):
    r = linked.link(secret_key="not-the-secret")
    assert r.status_code == 502 and r.json()["error"]["code"] == "storage_refused"
    assert r.json()["error"]["message"] == "The secret key is wrong, or the region is"
    assert not linked.settings.offsite_file.exists() and linked.s3.objects == {}
    for bad in ({"endpoint": "ftp://s3.example.com"}, {"endpoint": "https://user@s3.example.com"}, {"prefix": "/"},
                {"prefix": "a/../b"}, {"bucket": ""}, {"access_key": ""}):
        assert linked.link(**bad).status_code == 400, bad
    assert not linked.settings.offsite_file.exists()


def test_the_keys_never_come_back_to_the_page_and_an_empty_field_keeps_them(linked):
    linked.link()
    page = linked.client.get("/connect").text
    assert KEYS["secret_key"] not in page and KEYS["access_key"] not in page and "AKID\u2026 saved" in page
    # A bare name is taken as https.
    assert linked.link(access_key="", secret_key="", sound=True, endpoint="s3.example.com").status_code == 200
    saved = json.loads(linked.settings.offsite_file.read_text())
    assert saved["endpoint"] == "https://s3.example.com"
    assert saved["secret_key"] == KEYS["secret_key"] and saved["access_key"] == KEYS["access_key"] and saved["sound"] is True


def test_no_backup_carries_the_buckets_key(linked):
    linked.link()
    linked.app.state.backups.replace_all()
    for name, data in linked.s3.objects.items():
        assert KEYS["secret_key"].encode() not in data, name
    for path in linked.app.state.backups.list():
        assert KEYS["secret_key"].encode() not in path.read_bytes()


def test_linking_needs_the_owner(linked):
    linked.client.cookies.clear()
    assert linked.link().status_code == 401
    assert linked.client.post("/web/storage", json=FORM, headers={"Authorization": f"Bearer {APP_TOKEN}", **X}).status_code == 401
    assert linked.client.post("/web/storage/unlink", json={"remove": True}, headers=X).status_code == 401


# --- in step -----------------------------------------------------------------

def test_the_sound_of_work_goes_and_the_sound_of_private_stays_here(linked):
    work = linked.upload(mode="work")
    private = linked.upload(mode="private")
    linked.work()
    linked.link(sound=True)
    assert names(linked.s3, "sound") == [f"{work}/mic.aac"]
    assert linked.s3.objects[f"rec/sound/{work}/mic.aac"] == linked.audio.path(work, "mic").read_bytes()
    assert not any(private in k for k in linked.s3.objects)
    # Without the switch no sound goes at all.
    linked.link(sound=False)
    assert names(linked.s3, "sound") == []


def test_a_recording_that_waits_to_be_called_work_or_personal_stays_here(linked):
    linked.speech.opening = [{"speaker": "0", "start": 0.0, "end": 2.0, "text": "the birthday dinner is on Friday"}]
    linked.points.gate = {"call": "personal"}
    waiting = linked.upload(mode="work")
    linked.work()
    unheard = linked.upload(mode="work")                    # received, not yet looked at
    linked.link(sound=True)
    assert linked.get(waiting).json()["status"] == "waiting"
    assert not any(waiting in k or unheard in k for k in linked.s3.objects)


def test_what_is_deleted_here_is_removed_there(linked):
    keep, gone = linked.upload(mode="work"), linked.upload(mode="work")
    linked.work()
    linked.link(sound=True)
    old_backups = names(linked.s3, "backups")
    assert names(linked.s3, "sound") == sorted([f"{keep}/mic.aac", f"{gone}/mic.aac"])
    assert linked.client.post(f"/web/recordings/{gone}/delete", json={}, headers=X).status_code in (200, 204)
    assert names(linked.s3, "sound") == [f"{keep}/mic.aac"]
    # The database copies that still held it are gone there too, replaced by one made after.
    now = names(linked.s3, "backups")
    assert len(now) == 1 and now[0] not in old_backups
    assert now == [p.name for p in linked.app.state.backups.list()]


def test_work_turned_private_takes_its_sound_back(linked):
    cid = linked.upload(mode="work")
    linked.work()
    linked.link(sound=True)
    assert names(linked.s3, "sound") == [f"{cid}/mic.aac"]
    assert linked.client.post(f"/web/recordings/{cid}/mode", json={"mode": "private"}, headers=X).status_code == 200
    assert names(linked.s3, "sound") == []


def test_only_the_folder_is_ever_touched(linked):
    linked.s3.objects["other/thing.txt"] = b"not ours"
    linked.s3.objects["recordings-of-someone-else/a"] = b"not ours either"
    linked.s3.objects["rec/sound/stale/mic.aac"] = b"left from before"
    linked.link(sound=True)
    assert linked.s3.objects["other/thing.txt"] == b"not ours" and "recordings-of-someone-else/a" in linked.s3.objects
    assert "rec/sound/stale/mic.aac" not in linked.s3.objects


def test_a_long_listing_is_read_to_its_end(linked):
    linked.s3.page = 2
    for i in range(7):
        linked.s3.objects[f"rec/sound/old{i}/mic.aac"] = b"x"
    linked.link()
    assert names(linked.s3, "sound") == []


def test_a_bucket_that_is_down_is_said_and_tried_again(linked):
    cid = linked.upload(mode="work")
    linked.work()
    linked.link(sound=True)
    linked.s3.down = True
    assert linked.client.post(f"/web/recordings/{cid}/delete", json={}, headers=X).status_code in (200, 204)   # the delete itself is not held up
    assert names(linked.s3, "sound") == [f"{cid}/mic.aac"]
    page = linked.client.get("/connect").text
    assert "Not in step" in page and "did not answer" in page
    assert linked.client.post("/web/storage/sync", json={}, headers=X).status_code == 502
    linked.s3.down = False
    from app.main import housekeeping
    housekeeping(linked.app)
    assert names(linked.s3, "sound") == [] and "In step" in linked.client.get("/connect").text


def test_unlinking_can_empty_the_folder_or_leave_it(linked):
    linked.upload(mode="work")
    linked.work()
    linked.link(sound=True)
    linked.s3.objects["other/thing.txt"] = b"not ours"
    r = linked.client.post("/web/storage/unlink", json={"remove": True}, headers=X)
    assert r.status_code == 200 and r.json()["removed"] >= 2
    assert list(linked.s3.objects) == ["other/thing.txt"] and not linked.settings.offsite_file.exists()
    # Nothing is copied any more.
    linked.app.state.backups.replace_all()
    assert list(linked.s3.objects) == ["other/thing.txt"]
    assert linked.client.post("/web/storage/sync", json={}, headers=X).status_code == 409

    linked.link()
    assert linked.client.post("/web/storage/unlink", json={}, headers=X).json() == {"removed": 0}
    assert names(linked.s3, "backups") != []


def test_a_file_that_changed_is_sent_again(linked):
    cid = linked.upload(mode="work")
    linked.work()
    linked.link(sound=True)
    path = linked.audio.path(cid, "mic")
    path.write_bytes(adts(50))
    linked.app.state.mirror.sync()
    assert linked.s3.objects[f"rec/sound/{cid}/mic.aac"] == path.read_bytes()
