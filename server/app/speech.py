# SPDX-License-Identifier: LicenseRef-Akroa
"""Client for the speech service: POST {url}/asr, file in `audio_file`.

Two more calls serve voices: GET {url}/health says how the service splits
speakers, and POST {url}/voices turns one speaker's stretches of a track into
numbers that describe the voice. Those numbers are never logged and never put
in an error message.
"""
from __future__ import annotations

import json
import math
from dataclasses import dataclass
from pathlib import Path

import httpx

MAX_HOTWORDS = 60
MAX_HOTWORD_CHARS = 600


class SpeechError(Exception):
    def __init__(self, message: str, retryable: bool):
        super().__init__(message)
        self.retryable = retryable


@dataclass(frozen=True)
class Line:
    speaker: str
    start: float      # seconds into the file that was sent
    end: float
    text: str
    failed: bool = False


@dataclass(frozen=True)
class Voice:
    """One voice as numbers. `mean` and `std` say how this vector scores
    against a fixed set of public voices, which makes scores comparable
    between a quiet room and a phone line."""
    vector: tuple[float, ...]
    seconds: float
    mean: float
    std: float
    # How alike the two most different halves of this voice are, on the scale
    # of a match between two voices. Low means the speech service took two
    # people for one. None when it could not tell, or did not say.
    alike: float | None = None


@dataclass(frozen=True)
class VoiceAnswer:
    model: str
    voices: dict[str, Voice]


def hotword_text(words: list[str]) -> str:
    out, size = [], 0
    for word in words[:MAX_HOTWORDS]:
        if size + len(word) + 2 > MAX_HOTWORD_CHARS:
            break
        out.append(word)
        size += len(word) + 2
    return ", ".join(out)


class SpeechClient:
    def __init__(self, url: str, model: str = "", transport: httpx.AsyncBaseTransport | None = None,
                 timeout: float = 3600):
        self.url = url.rstrip("/")
        self.model = model
        self._transport = transport
        self._timeout = timeout

    @property
    def configured(self) -> bool:
        return bool(self.url)

    async def transcribe(self, path: Path, *, diarize: bool, hotwords: list[str], languages: tuple[str, ...] = (),
                         language: str | None = None, speakers: int | None = None) -> list[Line]:
        """`languages` are the ones the owner's meetings are held in. They
        are a hint for short pieces and force nothing. `language` forces one
        for every piece, and `speakers` fixes how many people are told apart."""
        with open(path, "rb") as f:
            return await self._send(path.name, f, diarize=diarize, hotwords=hotwords, languages=languages,
                                    language=language, speakers=speakers)

    async def transcribe_bytes(self, name: str, data: bytes, *, diarize: bool, hotwords: list[str]) -> list[Line]:
        """The same, for sound that exists only in memory."""
        return await self._send(name, data, diarize=diarize, hotwords=hotwords)

    async def splitter(self) -> str:
        """How the speech service tells speakers apart, from its health page.
        "" when it does not say."""
        if not self.configured:
            raise SpeechError("No speech service is set (SPEECH_URL)", retryable=True)
        try:
            async with httpx.AsyncClient(transport=self._transport, timeout=30) as client:
                response = await client.get(f"{self.url}/health")
            body = response.json() if response.status_code == 200 else {}
        except (httpx.HTTPError, ValueError) as e:
            raise SpeechError(f"The speech service did not answer: {type(e).__name__}", retryable=True) from e
        value = body.get("splitter") if isinstance(body, dict) else None
        return value if isinstance(value, str) else ""

    async def voices(self, path: Path, track: str, speakers: dict[str, list[tuple[float, float]]]) -> VoiceAnswer:
        """The voices of `speakers` in one track file. Each speaker comes with
        the stretches, in seconds of that file, where only they talk."""
        if not self.configured:
            raise SpeechError("No speech service is set (SPEECH_URL)", retryable=True)
        ranges = {label: [[round(a, 3), round(b, 3)] for a, b in spans] for label, spans in speakers.items()}
        try:
            with open(path, "rb") as f:
                async with httpx.AsyncClient(transport=self._transport, timeout=self._timeout) as client:
                    response = await client.post(f"{self.url}/voices", params={"track": track},
                                                 data={"speakers": json.dumps(ranges)},
                                                 files={"audio_file": (path.name, f, "audio/aac")})
        except httpx.HTTPError as e:
            raise SpeechError(f"The speech service did not answer: {type(e).__name__}", retryable=True) from e
        if response.status_code != 200:
            retryable = response.status_code in (408, 429) or response.status_code >= 500
            # The body of a failed answer is not quoted: it could hold what was sent.
            raise SpeechError(f"The speech service answered {response.status_code} for voices", retryable=retryable)
        try:
            body = response.json()
        except ValueError as e:
            raise SpeechError("The speech service's answer was not JSON", retryable=True) from e
        return parse_voices(body)

    async def _send(self, name: str, sound, *, diarize: bool, hotwords: list[str], languages: tuple[str, ...] = (),
                    language: str | None = None, speakers: int | None = None) -> list[Line]:
        if not self.configured:
            raise SpeechError("No speech service is set (SPEECH_URL)", retryable=True)
        params = {"diarize": "true" if diarize else "false"}
        if language:
            params["language"] = language
        elif languages:
            params["languages"] = ",".join(languages)
        if speakers and diarize:
            params["min_speakers"] = params["max_speakers"] = str(speakers)
        words = hotword_text(hotwords)
        if words:
            params["hotwords"] = words
        if self.model:
            params["model"] = self.model
        try:
            async with httpx.AsyncClient(transport=self._transport, timeout=self._timeout) as client:
                response = await client.post(f"{self.url}/asr", params=params,
                                             files={"audio_file": (name, sound, "audio/aac")})
        except httpx.HTTPError as e:
            raise SpeechError(f"The speech service did not answer: {type(e).__name__}", retryable=True) from e
        if response.status_code != 200:
            detail = ""
            try:
                body = response.json()
                detail = str(body.get("error", ""))[:200] if isinstance(body, dict) else ""
            except ValueError:
                pass
            retryable = response.status_code in (408, 429) or response.status_code >= 500
            raise SpeechError(f"The speech service answered {response.status_code}" + (f": {detail}" if detail else ""),
                              retryable=retryable)
        try:
            body = response.json()
        except ValueError as e:
            raise SpeechError("The speech service's answer was not JSON", retryable=True) from e
        return parse(body)


def _real(value) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def parse_voices(body: object) -> VoiceAnswer:
    """Keeps only voices that are well formed. Anything else is left out, as
    if that speaker had said too little."""
    if not isinstance(body, dict) or not isinstance(body.get("model"), str) or not isinstance(body.get("voices"), dict):
        raise SpeechError("The speech service's answer has no voices", retryable=True)
    out = {}
    for label, v in body["voices"].items():
        if not isinstance(label, str) or not isinstance(v, dict):
            continue
        vector = v.get("vector")
        if not isinstance(vector, list) or not 8 <= len(vector) <= 4096 or not all(_real(x) for x in vector):
            continue
        if not (_real(v.get("seconds")) and _real(v.get("mean")) and _real(v.get("std"))) or v["std"] <= 0:
            continue
        alike = float(v["alike"]) if _real(v.get("alike")) else None
        out[label] = Voice(tuple(float(x) for x in vector), float(v["seconds"]), float(v["mean"]), float(v["std"]), alike)
    return VoiceAnswer(body["model"][:80], out)


def parse(body: object) -> list[Line]:
    if not isinstance(body, dict) or not isinstance(body.get("segments"), list):
        raise SpeechError("The speech service's answer has no segments", retryable=True)
    # Turns the model could not transcribe come back twice: as a line reading
    # "[ERROR: ...]" and in `errors`. Either marks the line as failed.
    failed_at = set()
    for err in body.get("errors") or []:
        if isinstance(err, dict) and isinstance(err.get("start"), (int, float)):
            failed_at.add(round(float(err["start"]), 2))
    lines = []
    for seg in body["segments"]:
        if not isinstance(seg, dict):
            continue
        start, end, text = seg.get("start"), seg.get("end"), seg.get("text")
        if isinstance(start, bool) or isinstance(end, bool):
            continue
        if not isinstance(start, (int, float)) or not isinstance(end, (int, float)) or not isinstance(text, str):
            continue
        if end < start or start < 0:
            continue
        text = text.strip()
        failed = text.startswith("[ERROR:") or round(float(start), 2) in failed_at
        if not text and not failed:
            continue
        speaker = seg.get("speaker")
        lines.append(Line(str(speaker) if speaker is not None else "0", float(start), float(end), text, failed))
    return lines
