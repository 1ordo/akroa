# SPDX-License-Identifier: LicenseRef-Akroa
"""A copy outside this machine, in a bucket that speaks the S3 protocol.

The rule: the bucket's folder holds what this machine holds, and nothing
more. One sync lists the folder, removes what the machine no longer has, and
sends what is new. So everything that removes a file here (delete, forget,
Work turned Private, sound that is 14 days old, a backup replaced after a
removal) removes it there too, with no code of its own.

What is copied: the database copies from the backups folder, and, when the
owner turns it on, the sound of finished Work recordings. The sound of a
Private recording, or of one still waiting to be called work or personal,
never leaves this machine.

The link is the owner's choice, made on the web page and kept in one file
beside the data, outside the database, so no backup carries the bucket's key.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import hmac
import json
import logging
import os
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import quote, urlsplit
from xml.etree import ElementTree

import httpx

log = logging.getLogger("akroa.offsite")

EMPTY_HASH = hashlib.sha256(b"").hexdigest()
_SAFE = "-_.~"
FIELDS = ("endpoint", "bucket", "region", "prefix", "access_key", "secret_key")


class StorageError(Exception):
    """What went wrong with the bucket, in words that hold no key."""


def sign(method: str, host: str, path: str, query: dict[str, str], headers: dict[str, str], payload_hash: str,
         access_key: str, secret_key: str, region: str, now: dt.datetime) -> dict[str, str]:
    """AWS Signature Version 4 for S3. Returns the headers to send, host left
    out. `path` is the plain path: it is percent-encoded once, here."""
    stamp = now.strftime("%Y%m%dT%H%M%SZ")
    day = stamp[:8]
    every = {"host": host, "x-amz-content-sha256": payload_hash, "x-amz-date": stamp}
    every.update({k.lower(): v for k, v in headers.items()})
    names = sorted(every)
    canonical = "\n".join([
        method,
        quote(path, safe="/" + _SAFE),
        "&".join(f"{quote(k, safe=_SAFE)}={quote(str(v), safe=_SAFE)}" for k, v in sorted(query.items())),
        "".join(f"{k}:{' '.join(str(every[k]).split())}\n" for k in names),
        ";".join(names),
        payload_hash,
    ])
    scope = f"{day}/{region}/s3/aws4_request"
    to_sign = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = f"AWS4{secret_key}".encode()
    for part in (day, region, "s3", "aws4_request"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    out = {k: v for k, v in every.items() if k != "host"}
    out["Authorization"] = (f"AWS4-HMAC-SHA256 Credential={access_key}/{scope},"
                            f"SignedHeaders={';'.join(names)},Signature={signature}")
    return out


@dataclass(frozen=True)
class Held:
    size: int
    modified: float


class Bucket:
    """The four calls the mirror needs. Path-style addresses, which every
    S3-compatible service accepts: {endpoint}/{bucket}/{key}."""

    def __init__(self, endpoint: str, bucket: str, access_key: str, secret_key: str, region: str,
                 transport: httpx.BaseTransport | None = None, timeout: float = 120.0):
        url = urlsplit(endpoint)
        self.scheme, self.host = url.scheme, url.netloc
        self.root = f"{url.path.rstrip('/')}/{bucket}"
        self.access_key, self.secret_key, self.region = access_key, secret_key, region
        self.client = httpx.Client(transport=transport, timeout=timeout)

    def close(self) -> None:
        self.client.close()

    def _send(self, method: str, key: str = "", query: dict[str, str] | None = None, content=None,
              payload_hash: str = EMPTY_HASH, length: int | None = None) -> httpx.Response:
        query = query or {}
        path = f"{self.root}/{key}"
        headers = sign(method, self.host, path, query, {}, payload_hash, self.access_key, self.secret_key,
                       self.region, dt.datetime.now(dt.timezone.utc))
        if length is not None:
            headers["Content-Length"] = str(length)
        url = f"{self.scheme}://{self.host}{quote(path, safe='/' + _SAFE)}"
        if query:
            url += "?" + "&".join(f"{quote(k, safe=_SAFE)}={quote(str(v), safe=_SAFE)}" for k, v in sorted(query.items()))
        try:
            response = self.client.request(method, url, headers=headers, content=content)
        except httpx.HTTPError as e:
            raise StorageError(f"The bucket did not answer ({type(e).__name__})") from None
        if response.status_code >= 300:
            raise StorageError(_reason(response))
        return response

    def list(self, prefix: str) -> dict[str, Held]:
        held: dict[str, Held] = {}
        token = None
        while True:
            query = {"list-type": "2", "prefix": prefix}
            if token:
                query["continuation-token"] = token
            root = ElementTree.fromstring(self._send("GET", query=query).content)
            more, token = False, None
            for el in root:
                tag = el.tag.rsplit("}", 1)[-1]
                if tag == "Contents":
                    item = {c.tag.rsplit("}", 1)[-1]: c.text or "" for c in el}
                    when = dt.datetime.fromisoformat(item["LastModified"].replace("Z", "+00:00"))
                    held[item["Key"]] = Held(int(item["Size"]), when.timestamp())
                elif tag == "IsTruncated":
                    more = (el.text or "").strip().lower() == "true"
                elif tag == "NextContinuationToken":
                    token = el.text
            if not more or not token:
                return held

    def put(self, key: str, path: Path) -> None:
        digest = hashlib.sha256()
        with open(path, "rb") as f:
            for block in iter(lambda: f.read(1 << 20), b""):
                digest.update(block)
            size = f.tell()
            f.seek(0)
            # The service checks the bytes against the signed hash, so a file
            # that changed between the two reads is refused, not stored.
            self._send("PUT", key, content=iter(lambda: f.read(1 << 20), b""),
                       payload_hash=digest.hexdigest(), length=size)

    def put_bytes(self, key: str, data: bytes) -> None:
        self._send("PUT", key, content=data, payload_hash=hashlib.sha256(data).hexdigest(), length=len(data))

    def delete(self, key: str) -> None:
        self._send("DELETE", key)


def _reason(response: httpx.Response) -> str:
    code = ""
    try:
        for el in ElementTree.fromstring(response.content).iter():
            if el.tag.rsplit("}", 1)[-1] == "Code":
                code = (el.text or "").strip()[:60]
                break
    except ElementTree.ParseError:
        pass
    plain = {"AccessDenied": "The key is not allowed to do that in this bucket",
             "InvalidAccessKeyId": "The bucket does not know this access key",
             "SignatureDoesNotMatch": "The secret key is wrong, or the region is",
             "NoSuchBucket": "There is no bucket with this name there",
             "AuthorizationHeaderMalformed": "The region is wrong"}
    return plain.get(code) or f"The bucket answered {response.status_code}{' ' + code if code else ''}"


def clean(body: dict, old: dict | None) -> dict:
    """The owner's form, checked. An empty secret keeps the one already saved."""
    out = {}
    for name in FIELDS:
        value = body.get(name, "")
        if not isinstance(value, str) or len(value) > 300:
            raise ValueError(f"{name} must be text")
        out[name] = value.strip()
    # The page never gets the keys back, so an empty field keeps the saved one.
    for name in ("access_key", "secret_key"):
        if not out[name] and old:
            out[name] = old[name]
    if "://" not in out["endpoint"]:
        out["endpoint"] = "https://" + out["endpoint"]
    url = urlsplit(out["endpoint"])
    if url.scheme not in ("https", "http") or not url.netloc or url.query or url.fragment or "@" in url.netloc:
        raise ValueError("The address must be the service's own, like s3.example.com, with no bucket and no key in it")
    out["endpoint"] = f"{url.scheme}://{url.netloc}{url.path.rstrip('/')}"
    out["region"] = out["region"] or "us-east-1"
    # Removal is confined to this folder, so it has to be one.
    out["prefix"] = out["prefix"].strip("/") + "/"
    if out["prefix"] == "/" or ".." in out["prefix"]:
        raise ValueError("Name a folder in the bucket. Only that folder is ever changed.")
    for name, label in (("bucket", "the bucket"), ("access_key", "the access key"), ("secret_key", "the secret key")):
        if not out[name]:
            raise ValueError(f"Fill in {label}")
    out["sound"] = body.get("sound") is True
    return out


class Mirror:
    def __init__(self, file: Path, db, backup_dir: Path, audio, transport: httpx.BaseTransport | None = None,
                 background: bool = True):
        self.file, self.db, self.backup_dir, self.audio, self.transport = file, db, backup_dir, audio, transport
        self.background = background           # False in tests: a requested sync runs at once
        self._lock = threading.Lock()          # one sync at a time
        self._flag = threading.Lock()
        self._running = self._again = False
        self.last: dict = {}

    # --- the link ------------------------------------------------------------

    def config(self) -> dict | None:
        try:
            return json.loads(self.file.read_text())
        except (OSError, ValueError):
            return None

    def public(self) -> dict:
        """For the page. The secret key never leaves the server again."""
        cfg = self.config()
        if not cfg:
            return {"linked": False}
        return {"linked": True, **{k: cfg[k] for k in ("endpoint", "bucket", "region", "prefix", "sound")},
                "access_key": cfg["access_key"][:4] + "\u2026", "last": dict(self.last)}

    def _bucket(self, cfg: dict) -> Bucket:
        return Bucket(cfg["endpoint"], cfg["bucket"], cfg["access_key"], cfg["secret_key"], cfg["region"],
                      transport=self.transport)

    def link(self, body: dict) -> dict:
        """Checks that the key can write, list and remove in the folder, and
        only then saves. Raises ValueError or StorageError with the reason."""
        cfg = clean(body, self.config())
        bucket = self._bucket(cfg)
        probe = f"{cfg['prefix']}.link-check-{os.urandom(6).hex()}"
        try:
            bucket.put_bytes(probe, b"akroa")
            seen = probe in bucket.list(probe)
            bucket.delete(probe)
        finally:
            bucket.close()
        if not seen:
            raise StorageError("The bucket took a file and then did not list it")
        tmp = self.file.with_suffix(".tmp")
        tmp.write_text(json.dumps(cfg))
        os.chmod(tmp, 0o600)
        os.replace(tmp, self.file)
        self.last = {}
        return self.public()

    def unlink(self, remove: bool) -> int:
        """Ends the link. With `remove`, the folder in the bucket is emptied
        first, so nothing stays there that this machine can no longer reach."""
        removed = 0
        with self._lock:
            cfg = self.config()
            if cfg and remove:
                bucket = self._bucket(cfg)
                try:
                    for key in bucket.list(cfg["prefix"]):
                        bucket.delete(key)
                        removed += 1
                finally:
                    bucket.close()
            self.file.unlink(missing_ok=True)
            self.last = {}
        return removed

    # --- keeping in step -----------------------------------------------------

    def wanted(self, cfg: dict) -> dict[str, Path]:
        want = {f"{cfg['prefix']}backups/{p.name}": p for p in self.backup_dir.glob("akroa-*.sqlite")}
        if cfg.get("sound"):
            # Finished Work only, the rule the MCP and Slack follow: a recording
            # that waits for "is this personal?" has not left the machine.
            with self.db.tx() as t:
                work = [r[0] for r in t.all("SELECT client_id FROM recordings WHERE mode = 'work' AND status = 'done'")]
            for cid in work:
                folder = self.audio.folder(cid)
                if folder.is_dir():
                    for p in folder.iterdir():
                        if p.is_file() and not p.name.startswith("."):
                            want[f"{cfg['prefix']}sound/{cid}/{p.name}"] = p
        return want

    def sync(self) -> dict | None:
        with self._lock:
            cfg = self.config()
            if not cfg:
                return None
            result = {"at": int(time.time()), "ok": False, "error": "", "copied": 0, "removed": 0, "held": 0}
            bucket = self._bucket(cfg)
            try:
                want = self.wanted(cfg)
                have = bucket.list(cfg["prefix"])
                # What must go, goes first.
                for key in sorted(set(have) - set(want)):
                    bucket.delete(key)
                    result["removed"] += 1
                for key, path in sorted(want.items()):
                    try:
                        stat = path.stat()
                        there = have.get(key)
                        if there is None or there.size != stat.st_size or there.modified < stat.st_mtime:
                            bucket.put(key, path)
                            result["copied"] += 1
                        result["held"] += 1
                    except FileNotFoundError:
                        pass                                   # removed meanwhile: the next sync sees it gone
                result["ok"] = True
            except StorageError as e:
                result["error"] = str(e)
                log.error("the copy in the bucket is not in step (%s)", e)
            finally:
                bucket.close()
            self.last = result
            return result

    def request(self) -> None:
        """Asks for a sync soon, without waiting for it. Requests that arrive
        while one runs become one more run after it."""
        if self.config() is None:
            return
        if not self.background:
            self.sync()
            return
        with self._flag:
            if self._running:
                self._again = True
                return
            self._running = True
        threading.Thread(target=self._run, name="offsite", daemon=True).start()

    def _run(self) -> None:
        while True:
            try:
                self.sync()
            except Exception as e:                               # never take the server down
                log.error("the copy in the bucket failed (%s)", type(e).__name__)
            with self._flag:
                if not self._again:
                    self._running = False
                    return
                self._again = False
