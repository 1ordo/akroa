# SPDX-License-Identifier: LicenseRef-Akroa
"""Builds the app. `create_app` takes the settings and, for tests, stand-ins
for the three outside services (speech, points, Slack)."""
from __future__ import annotations

import asyncio
import logging
import os
import re
import time
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import RedirectResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from . import api, mcp, purge, web
from .auth import RedactSecrets
from .backup import Backups
from .config import Settings, from_env
from .db import Database
from .offsite import Mirror
from .errors import ApiError, error_response
from .points import PointsClient
from .speech import SpeechClient
from .store import AudioStore
from .text import now_ms
from .worker import Worker

log = logging.getLogger("akroa")

_CODES = {400: "bad_request", 401: "unauthorized", 403: "forbidden", 404: "not_found", 405: "method_not_allowed",
          408: "timeout", 413: "too_large", 415: "unsupported_media_type", 429: "too_many_requests"}


_TRACK = re.compile(r"/api/v1/recordings/[^/]+/tracks/[^/]+")


class BodyLimit:
    """Refuses a large body before anything reads it.

    FastAPI reads a JSON or form body into memory before it checks the token,
    so without this anyone who can reach the server could fill its memory. A
    track's sound is left out: that route checks the token first, writes to
    disk as it reads, and stops at the size that was registered."""

    def __init__(self, app, limit: int):
        self.app, self.limit = app, limit

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or _TRACK.fullmatch(scope["path"]):
            return await self.app(scope, receive, send)
        declared = dict(scope["headers"]).get(b"content-length")
        if declared is not None and (not declared.isdigit() or int(declared) > self.limit):
            return await self._refuse(scope, receive, send)
        seen, started = 0, False

        async def counted():
            nonlocal seen
            message = await receive()
            if message["type"] == "http.request":
                seen += len(message.get("body", b""))
                if seen > self.limit:
                    raise _TooLarge()
            return message

        async def watched(message):
            nonlocal started
            started = started or message["type"] == "http.response.start"
            await send(message)

        try:
            await self.app(scope, counted, watched)
        except _TooLarge:
            if not started:
                await self._refuse(scope, receive, send)

    async def _refuse(self, scope, receive, send):
        response = error_response(413, "too_large", "The request is too large")
        response.headers["Connection"] = "close"
        await response(scope, receive, send)


class _TooLarge(BaseException):
    """Not an Exception, so nothing between the reader and BodyLimit turns
    it into another answer."""


def housekeeping(app: FastAPI) -> dict:
    """Run now and then: old sound goes, a backup is made once a day."""
    state = app.state
    with state.db.tx() as t:
        expired = purge.expire_audio(t, state.audio, state.settings.audio_days)
        t.execute("DELETE FROM sessions WHERE expires_ms < ?", (now_ms(),))
    backups = state.backups.list()
    made = False
    if not backups or backups[-1].stat().st_mtime < time.time() - 24 * 3600:
        state.backups.nightly()
        made = True
    # New sound, sound that expired just now, and anything an earlier try could not send.
    state.mirror.request()
    return {"audio_expired": expired, "backup_made": made}


async def _housekeeping_loop(app: FastAPI) -> None:
    await asyncio.sleep(60)
    while True:
        try:
            await asyncio.to_thread(housekeeping, app)
        except Exception as e:
            log.error("housekeeping failed (%s)", type(e).__name__)
        await asyncio.sleep(3600)


def keep_private(data_dir: Path) -> None:
    """Recordings and what was said in them are for the account that runs the
    server and nobody else on the machine. Everything made from now on is
    owner-only, and whatever is already in the data folder is made so."""
    os.umask(0o077)
    data_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(data_dir, 0o700)
    for root, folders, files in os.walk(data_dir):
        for name in folders:
            os.chmod(Path(root, name), 0o700)
        for name in files:
            os.chmod(Path(root, name), 0o600)


def create_app(settings: Settings | None = None, *, speech_transport=None, points_transport=None,
               slack_transport=None, storage_transport=None, run_worker: bool = True) -> FastAPI:
    settings = settings or from_env()
    settings.validate()

    redact = RedactSecrets([settings.app_token, settings.mcp_token, settings.points_api_key])
    for name in ("", "uvicorn", "uvicorn.error", "uvicorn.access", "akroa"):
        logger = logging.getLogger(name)
        logger.addFilter(redact)
        for handler in logger.handlers:
            handler.addFilter(redact)

    keep_private(settings.data_dir)
    db = Database(settings.db_path)
    audio = AudioStore(settings.audio_dir)
    backups = Backups(db, settings.backup_dir, settings.backup_days)
    mirror = Mirror(settings.offsite_file, db, settings.backup_dir, audio, transport=storage_transport,
                    background=run_worker)
    backups.on_change = mirror.request
    worker = Worker(db, audio, settings,
                    SpeechClient(settings.speech_url, settings.speech_model, transport=speech_transport),
                    PointsClient(settings.points_url, settings.points_model, settings.points_api_key,
                                 transport=points_transport),
                    backups=backups, slack_transport=slack_transport)

    # After a restart: put back what was mid-flight, and remove sound that no
    # recording owns any more.
    worker.recover()
    with db.tx() as t:
        known = {r[0] for r in t.all("SELECT client_id FROM recordings")}
    audio.sweep(known)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        tasks = []
        if run_worker:
            tasks = [asyncio.create_task(worker.run_forever()), asyncio.create_task(_housekeeping_loop(app))]
        try:
            yield
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    app = FastAPI(title="akroa", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    app.state.settings, app.state.db, app.state.audio = settings, db, audio
    app.state.backups, app.state.worker, app.state.mirror = backups, worker, mirror
    app.add_middleware(BodyLimit, limit=settings.max_body_bytes)

    def wants_json(request: Request) -> bool:
        path = request.url.path
        return path.startswith(("/api/", "/mcp", "/web/")) or "text/html" not in request.headers.get("accept", "")

    @app.exception_handler(ApiError)
    async def _api_error(request: Request, exc: ApiError):
        return error_response(exc.status, exc.code, exc.message, exc.headers)

    @app.exception_handler(web.NeedsLogin)
    async def _login(request: Request, exc: web.NeedsLogin):
        return RedirectResponse(web.login_address(request), status_code=303)

    @app.exception_handler(RequestValidationError)
    async def _validation(request: Request, exc: RequestValidationError):
        # 422 is kept for one thing only: bytes that do not match their hash.
        return error_response(400, "bad_request", "The request could not be read")

    @app.exception_handler(StarletteHTTPException)
    async def _http(request: Request, exc: StarletteHTTPException):
        if not wants_json(request) and exc.status_code == 404:
            return web.not_found_page(request)
        return error_response(exc.status_code, _CODES.get(exc.status_code, f"http_{exc.status_code}"),
                              str(exc.detail) if isinstance(exc.detail, str) else "Error", getattr(exc, "headers", None))

    @app.exception_handler(Exception)
    async def _crash(request: Request, exc: Exception):
        log.error("unhandled %s on %s", type(exc).__name__, request.url.path)
        return error_response(500, "internal", "Something went wrong on the server")

    @app.get("/healthz", include_in_schema=False)
    def healthz():
        # For Docker. Says nothing about what the server holds.
        return {"status": "ok"}

    app.include_router(api.router)
    app.include_router(mcp.router)
    app.include_router(web.router)
    web.mount(app)
    return app


def app_from_env() -> FastAPI:
    """What uvicorn runs: `uvicorn app.main:app_from_env --factory`."""
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    return create_app()
