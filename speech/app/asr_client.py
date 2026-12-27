# SPDX-License-Identifier: LicenseRef-Akroa
"""Client for a transcription server that speaks the OpenAI-style
/v1/audio/transcriptions route."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass

import httpx


class TranscribeError(Exception):
    pass


@dataclass(frozen=True)
class Backend:
    name: str      # the id a caller picks, e.g. "qwen3-asr"
    url: str       # e.g. http://asr:8080
    model: str     # the model id that server answers to


class Transcriber:
    def __init__(self, backend: Backend, timeout: float = 300.0, retries: int = 2):
        self.backend = backend
        self.timeout = timeout
        self.retries = retries
        self._lock = asyncio.Lock()      # one request at a time per ASR server

    async def __call__(self, wav: bytes, prompt: str | None, language: str | None) -> tuple[str, str | None]:
        data = {"model": self.backend.model, "response_format": "verbose_json"}
        if prompt:
            data["prompt"] = prompt
        if language:
            data["language"] = language
        last = "no attempt made"
        async with self._lock:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                for attempt in range(self.retries + 1):
                    if attempt:
                        await asyncio.sleep(1.5 * attempt)
                    try:
                        r = await client.post(f"{self.backend.url}/v1/audio/transcriptions",
                                              data=data, files={"file": ("turn.wav", wav, "audio/wav")})
                    except httpx.HTTPError as e:
                        last = f"{type(e).__name__}: {e}"[:300]
                        continue
                    if r.status_code == 200:
                        body = r.json()
                        return (body.get("text") or "").strip(), body.get("language")
                    try:
                        err = r.json().get("error", {})
                        last = f"HTTP {r.status_code}: {err.get('message', '')}"[:300]
                        bad_request = err.get("type") == "invalid_request_error"
                    except ValueError:
                        last, bad_request = f"HTTP {r.status_code}", False
                    if bad_request or r.status_code in (400, 404, 413, 422):
                        break                    # the same request would fail again
        raise TranscribeError(f"{self.backend.name}: {last}")
