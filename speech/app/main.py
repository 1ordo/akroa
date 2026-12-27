# SPDX-License-Identifier: LicenseRef-Akroa
"""Speech service: the layer between the Akroa server and the transcription servers.

POST /asr       multipart field audio_file, options in the query string
POST /voices    multipart field audio_file, form field speakers, query track
GET  /health
GET  /v1/models
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import tempfile
import time

import httpx
from fastapi import FastAPI, File, Form, Query, UploadFile
from fastapi.responses import JSONResponse

from . import pipeline, voiceprint
from .asr_client import Backend, Transcriber
from .audio import AudioError, decode_to_16k_mono
from .turns import PlanConfig

logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO"),
                    format="%(asctime)s %(levelname)s %(name)s %(message)s")
log = logging.getLogger("speech")


# Hint words and prompts ride along with every piece of audio. A cap keeps a
# long list from crowding the model, and keeps one request from carrying a book.
MAX_PROMPT_CHARS = 1000


def capped(text: str | None) -> str | None:
    return text[:MAX_PROMPT_CHARS] if text else text


def env_float(name: str, default: float) -> float:
    return float(os.environ.get(name, default))


def load_backends() -> dict[str, Backend]:
    raw = json.loads(os.environ.get("ASR_BACKENDS", "{}"))
    return {name: Backend(name, b["url"].rstrip("/"), b.get("model", name)) for name, b in raw.items()}


class Deps:
    """Everything with side effects, in one place so tests can swap it."""

    def __init__(self):
        self.backends = load_backends()
        self.default_model = os.environ.get("DEFAULT_MODEL") or next(iter(self.backends), "")
        self.transcribers = {n: Transcriber(b, timeout=env_float("ASR_TIMEOUT", 300))
                             for n, b in self.backends.items()}
        self.decode = decode_to_16k_mono
        self.plan = PlanConfig(merge_gap=env_float("MERGE_GAP", 1.0),
                               target_len=env_float("TARGET_TURN_SECONDS", 30.0),
                               max_len=env_float("MAX_TURN_SECONDS", 36.0))
        self.default_diarize = os.environ.get("DEFAULT_DIARIZE", "true").lower() == "true"
        self.filter_music = os.environ.get("FILTER_MUSIC", "true").lower() == "true"
        self.on_turn_error = os.environ.get("ON_TURN_ERROR", "mark")
        self.jobs = asyncio.Semaphore(int(os.environ.get("MAX_JOBS", "1")))
        self._analyzer = None

    @property
    def analyzer(self):
        if self._analyzer is None:
            from .analysis import Analyzer      # imported late: tests do not need sherpa-onnx
            self._analyzer = Analyzer(
                os.environ.get("MODELS_DIR", "/models"),
                threads=int(os.environ.get("ANALYSIS_THREADS", "4")),
                vad_threshold=env_float("VAD_THRESHOLD", 0.5),
                music_threshold=env_float("MUSIC_THRESHOLD", 0.5),
                speech_threshold=env_float("MUSIC_SPEECH_THRESHOLD", 0.3),
                music_min_seconds=env_float("MUSIC_MIN_SECONDS", 2.0),
                cluster_threshold=env_float("SPEAKER_CLUSTER_THRESHOLD", 0.5),
                splitter=os.environ.get("SPEAKER_SPLITTER", "auto"))
        return self._analyzer


app = FastAPI(title="speech service", docs_url=None, redoc_url=None)
deps: Deps | None = None


def get_deps() -> Deps:
    global deps
    if deps is None:
        deps = Deps()
    return deps


def error(status: int, message: str, **extra) -> JSONResponse:
    return JSONResponse(status_code=status, content={"error": message, **extra})


@app.get("/health")
async def health():
    d = get_deps()
    states = {}
    async with httpx.AsyncClient(timeout=3) as client:
        for name, b in d.backends.items():
            try:
                states[name] = "up" if (await client.get(f"{b.url}/health")).status_code == 200 else "down"
            except httpx.HTTPError:
                states[name] = "down"
    # Which splitter this install runs. The Akroa server reads it to know
    # whether a microphone track can be split into the people around it.
    return {"status": "ok", "models": states, "default_model": d.default_model,
            "splitter": getattr(d.analyzer, "splitter", "pyannote")}


@app.get("/v1/models")
async def models():
    d = get_deps()
    return {"object": "list",
            "data": [{"id": n, "object": "model", "owned_by": "local"} for n in d.backends]}


@app.post("/asr")
async def asr(audio_file: UploadFile = File(...),
              language: str | None = Query(None),
              languages: str | None = Query(None),
              diarize: bool | None = Query(None),
              enable_diarization: bool | None = Query(None),
              min_speakers: int | None = Query(None, ge=1),
              max_speakers: int | None = Query(None, ge=1),
              initial_prompt: str | None = Query(None),
              hotwords: str | None = Query(None),
              model: str | None = Query(None)):
    d = get_deps()
    name = (model or "").strip() or d.default_model
    if name not in d.transcribers:
        return error(400, f"unknown model '{name}'", available=list(d.transcribers))
    if min_speakers and max_speakers and min_speakers > max_speakers:
        return error(400, "min_speakers is larger than max_speakers")
    want_diarize = diarize if diarize is not None else enable_diarization
    opts = pipeline.Options(
        model=name,
        language=(language or "").strip() or None if (language or "").strip().lower() != "auto" else None,
        diarize=d.default_diarize if want_diarize is None else want_diarize,
        min_speakers=min_speakers, max_speakers=max_speakers,
        initial_prompt=capped(initial_prompt), hotwords=capped(hotwords),
        filter_music=d.filter_music, on_turn_error=d.on_turn_error,
        languages=tuple(x.strip().lower() for x in (languages or "").split(",") if x.strip())[:8])

    t0 = time.monotonic()
    tmp = tempfile.NamedTemporaryFile(prefix="upload-", delete=False)
    try:
        size = 0
        while chunk := await audio_file.read(1 << 20):
            tmp.write(chunk)
            size += len(chunk)
        tmp.close()
        async with d.jobs:
            try:
                samples = await asyncio.to_thread(d.decode, tmp.name)
            except AudioError as e:
                return error(400, str(e))
            if len(samples) == 0:
                return error(400, "the upload holds no audio")
            try:
                result = await pipeline.run(samples, opts, d.analyzer, d.transcribers[name], d.plan)
            except pipeline.AllTurnsFailed as e:
                return error(502, f"transcription failed for every turn: {e.errors[0]['error']}", errors=e.errors)
            except pipeline.TurnFailed as e:
                return error(502, f"transcription failed for {len(e.errors)} turn(s)", errors=e.errors)
    finally:
        try:
            os.unlink(tmp.name)
        except OSError:
            pass
    result["timing"]["total"] = round(time.monotonic() - t0, 2)
    # Counts and timings only. Transcript text and prompts are never logged.
    log.info("done model=%s audio=%.1fs bytes=%d segments=%d failed=%d music_dropped=%.1fs timing=%s",
             name, result["audio_seconds"], size, len(result["segments"]), len(result["errors"]),
             result["dropped"]["music_seconds"], result["timing"])
    return result


MAX_VOICE_SPEAKERS = 16
MAX_VOICE_RANGES = 2000


def parse_speakers(raw: str) -> dict[str, list[tuple[float, float]]] | None:
    """{"label": [[start, end], ...]} in seconds, or None when it is anything else."""
    try:
        body = json.loads(raw)
    except ValueError:
        return None
    if not isinstance(body, dict) or not 0 < len(body) <= MAX_VOICE_SPEAKERS:
        return None
    out = {}
    for label, ranges in body.items():
        if not isinstance(label, str) or not label or len(label) > 64:
            return None
        if not isinstance(ranges, list) or len(ranges) > MAX_VOICE_RANGES:
            return None
        clean = []
        for r in ranges:
            if not isinstance(r, list) or len(r) != 2:
                return None
            if any(isinstance(x, bool) or not isinstance(x, (int, float)) for x in r):
                return None
            if not 0 <= r[0] < r[1]:
                return None
            clean.append((float(r[0]), float(r[1])))
        out[label] = clean
    return out


@app.post("/voices")
async def voices(audio_file: UploadFile = File(...), speakers: str = Form(...), track: str = Query("mic")):
    """A voice vector for each speaker the caller names, made from the
    stretches it gives. The vectors are in the answer and nowhere else: not on
    disk, not in memory after the request, not in the log."""
    d = get_deps()
    if track not in voiceprint.TRACKS:
        return error(400, f"track must be one of {list(voiceprint.TRACKS)}")
    wanted = parse_speakers(speakers)
    if wanted is None:
        return error(400, 'speakers must be JSON like {"label": [[start, end], ...]} with times in seconds')
    t0 = time.monotonic()
    tmp = tempfile.NamedTemporaryFile(prefix="upload-", delete=False)
    try:
        while chunk := await audio_file.read(1 << 20):
            tmp.write(chunk)
        tmp.close()
        async with d.jobs:
            try:
                samples = await asyncio.to_thread(d.decode, tmp.name)
            except AudioError as e:
                return error(400, str(e))
            if len(samples) == 0:
                return error(400, "the upload holds no audio")
            found = await asyncio.to_thread(d.analyzer.voices, samples, wanted, track)
    finally:
        try:
            os.unlink(tmp.name)
        except OSError:
            pass
    # Counts and timings only.
    log.info("voices track=%s asked=%d made=%d seconds=%.2f", track, len(wanted), len(found), time.monotonic() - t0)
    return {"model": voiceprint.VOICE_MODEL, "voices": found}
