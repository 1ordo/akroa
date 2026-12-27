# SPDX-License-Identifier: LicenseRef-Akroa
"""Who may do what.

Two tokens. The app token is for the apps and the web page and may do
everything. The MCP token may only read, and only at /mcp/. Neither is ever
written to a log, a URL or the database.
"""
from __future__ import annotations

import hashlib
import hmac
import logging
import secrets

from fastapi import Request

from .db import Database
from .errors import ApiError
from .text import now_ms

COOKIE = "akroa_session"
SESSION_DAYS = 30


def same(a: str, b: str) -> bool:
    """Compares two secrets in constant time."""
    return hmac.compare_digest(hashlib.sha256(a.encode()).digest(), hashlib.sha256(b.encode()).digest())


def bearer(request: Request) -> str | None:
    header = request.headers.get("authorization", "")
    scheme, _, value = header.partition(" ")
    if scheme.lower() != "bearer" or not value.strip():
        return None
    return value.strip()


def require_app(request: Request) -> None:
    """The apps' door: the app token, as a bearer token."""
    settings = request.app.state.settings
    token = bearer(request)
    if token is None:
        raise ApiError(401, "unauthorized", "Missing bearer token", {"WWW-Authenticate": "Bearer"})
    if same(token, settings.app_token):
        return
    if same(token, settings.mcp_token):
        raise ApiError(403, "forbidden", "This token may only read through the MCP")
    raise ApiError(401, "unauthorized", "Wrong token", {"WWW-Authenticate": "Bearer"})


def require_mcp(request: Request) -> None:
    """The MCP's door: the read-only token, and nothing else."""
    settings = request.app.state.settings
    token = bearer(request)
    if token is None:
        raise ApiError(401, "unauthorized", "Missing bearer token", {"WWW-Authenticate": "Bearer"})
    if same(token, settings.mcp_token):
        return
    if same(token, settings.app_token):
        raise ApiError(403, "forbidden", "Use the MCP token here, not the app token")
    raise ApiError(401, "unauthorized", "Wrong token", {"WWW-Authenticate": "Bearer"})


# --- the web page's session -------------------------------------------------

def _hash(session_id: str) -> str:
    return hashlib.sha256(session_id.encode()).hexdigest()


def open_session(db: Database) -> str:
    session_id = secrets.token_urlsafe(32)
    now = now_ms()
    with db.tx() as t:
        t.execute("DELETE FROM sessions WHERE expires_ms < ?", (now,))
        t.execute("INSERT INTO sessions(id_hash, created_ms, expires_ms) VALUES(?, ?, ?)",
                  (_hash(session_id), now, now + SESSION_DAYS * 24 * 3600 * 1000))
    return session_id


def close_session(db: Database, session_id: str | None) -> None:
    if session_id:
        with db.tx() as t:
            t.execute("DELETE FROM sessions WHERE id_hash = ?", (_hash(session_id),))


def has_session(request: Request) -> bool:
    session_id = request.cookies.get(COOKIE)
    if not session_id:
        return False
    with request.app.state.db.tx() as t:
        row = t.one("SELECT expires_ms FROM sessions WHERE id_hash = ?", (_hash(session_id),))
    return row is not None and row["expires_ms"] > now_ms()


def same_origin(request: Request) -> bool:
    """A page on another site must not be able to press our buttons.

    Browsers say where a request came from in two headers. Sec-Fetch-Site is
    the plain one: the browser sets it and a page cannot change it. Origin is
    the older one, and reads "null" in some cases even from our own page, so
    it is only used when the first is missing. A client that sends neither is
    not a browser, and so carries nobody's cookie by accident."""
    site = request.headers.get("sec-fetch-site")
    if site is not None:
        return site == "same-origin"
    origin = request.headers.get("origin")
    if origin is None:
        return True
    host = request.headers.get("x-forwarded-host") or request.headers.get("host", "")
    return origin.split("://", 1)[-1] == host


def source_address(request: Request) -> str:
    """The address a request came from, for counting wrong tries.

    A proxy in front adds the caller's address at the end of X-Forwarded-For,
    so the last entry is the one the proxy saw itself. Anything before it was
    sent by the caller and proves nothing."""
    forwarded = request.headers.get("x-forwarded-for", "").rsplit(",", 1)[-1].strip()
    return forwarded or (request.client.host if request.client else "unknown")


class RedactSecrets(logging.Filter):
    """Last line of defence: if a token ever reaches a log record, it is
    replaced before the record is written."""

    def __init__(self, secrets_: list[str]):
        super().__init__()
        self._secrets = [s for s in secrets_ if s]

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            message = record.getMessage()
        except Exception:
            return True
        if any(s in message for s in self._secrets):
            for s in self._secrets:
                message = message.replace(s, "[hidden]")
            record.msg, record.args = message, None
        return True
