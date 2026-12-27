# SPDX-License-Identifier: LicenseRef-Akroa
"""The job itself: analyse the audio, plan the turns, transcribe each one.

The analyzer and the transcriber are passed in, so this runs in tests with fakes.
"""
from __future__ import annotations

import asyncio
import logging
import re
import time
from collections import defaultdict
from dataclasses import dataclass

import numpy as np

from .asr_client import TranscribeError
from .audio import SAMPLE_RATE, wav_bytes
from .turns import PlanConfig, Turn, close_gaps, plan_turns

log = logging.getLogger("speech.pipeline")

LANGUAGE_CODES = {"arabic": "ar", "english": "en", "chinese": "zh", "french": "fr", "german": "de",
                  "spanish": "es", "italian": "it", "portuguese": "pt", "russian": "ru",
                  "turkish": "tr", "japanese": "ja", "korean": "ko", "hindi": "hi",
                  "dutch": "nl", "persian": "fa", "urdu": "ur", "indonesian": "id"}


@dataclass
class Options:
    model: str
    language: str | None = None
    diarize: bool = True
    min_speakers: int | None = None
    max_speakers: int | None = None
    initial_prompt: str | None = None
    hotwords: str | None = None
    filter_music: bool = True
    on_turn_error: str = "mark"      # "mark": keep going and flag the turn. "fail": fail the upload.
    # Language codes the caller expects to hear. A short piece in one of them
    # is real however little of it there is. Empty: go by what is heard.
    languages: tuple[str, ...] = ()


class AllTurnsFailed(Exception):
    def __init__(self, errors):
        super().__init__(f"all {len(errors)} turns failed")
        self.errors = errors


class TurnFailed(Exception):
    def __init__(self, errors):
        super().__init__(f"{len(errors)} turn(s) failed")
        self.errors = errors


def join_prompt(initial_prompt: str | None, hotwords: str | None) -> str | None:
    parts = [p.strip() for p in (initial_prompt, hotwords) if p and p.strip()]
    return "\n".join(parts) or None


def r2(x: float) -> float:
    return round(float(x), 2)


# A short piece is the only kind the model gets badly wrong: with a second of
# sound it can answer in a language nobody spoke. Longer ones are left alone.
STRAY_MAX_SECONDS = 4.0
# A language that carries this share of the talk is spoken in the recording.
SPOKEN_SHARE = 0.05

_NOT_WORDS = re.compile(r"[\W_]+")


def _plain(text: str) -> str:
    return " ".join(_NOT_WORDS.sub(" ", text.lower()).split())


def repeats_prompt(text: str, prompt: str | None) -> bool:
    """Whether the model answered with its own hint words: three of them in a
    row, in the order they were given. A sentence that happens to hold some of
    the names does not have them lined up like the list."""
    if not prompt or not text:
        return False
    terms = [t for t in (_plain(part) for part in re.split(r"[,\n]", prompt)) if t]
    heard = f" {_plain(text)} "
    return any(f" {' '.join(terms[i:i + 3])} " in heard for i in range(len(terms) - 2))


def code_of(language) -> str | None:
    """The short code of a language, whichever way the model or the caller named it."""
    if not language:
        return None
    name = str(language).strip().lower()
    return LANGUAGE_CODES.get(name, name) or None


async def run(samples: np.ndarray, opts: Options, analyzer, transcribe,
              cfg: PlanConfig | None = None) -> dict:
    cfg = cfg or PlanConfig()
    duration = len(samples) / SAMPLE_RATE
    timing: dict[str, float] = {}

    async def timed(name, fn, *args):
        t0 = time.monotonic()
        out = await asyncio.to_thread(fn, *args)
        timing[name] = r2(time.monotonic() - t0)
        return out

    speech = await timed("find_speech", analyzer.speech_intervals, samples)
    music = await timed("find_music", analyzer.music_intervals, samples) if opts.filter_music else []
    if opts.diarize:
        raw = await timed("speakers", analyzer.diarize, samples, opts.min_speakers, opts.max_speakers)
    else:
        raw = [Turn("0", s, e) for s, e in close_gaps(speech, cfg.merge_gap)]
    turns, stats = plan_turns(raw, speech, music, cfg)

    prompt = join_prompt(opts.initial_prompt, opts.hotwords)
    segments, errors, empty = [], [], 0
    heard: list[tuple[Turn, str | None]] = []       # beside `segments`: the turn and its language
    prompt_echoes = 0

    async def hear(t: Turn, language: str | None) -> tuple[str, str | None]:
        """One piece as text. An answer that is the hint words themselves is
        not kept: the piece is heard again with no hints."""
        nonlocal prompt_echoes
        a, b = int(t.start * SAMPLE_RATE), int(t.end * SAMPLE_RATE)
        wav = wav_bytes(samples[a:b])
        text, lang = await transcribe(wav, prompt, language)
        if repeats_prompt(text, prompt):
            prompt_echoes += 1
            text, lang = await transcribe(wav, None, language)
        return text, lang

    t0 = time.monotonic()
    for i, t in enumerate(turns):
        try:
            text, lang = await hear(t, opts.language)
        except TranscribeError as e:
            err = {"turn": i, "speaker": t.speaker, "start": r2(t.start), "end": r2(t.end), "error": str(e)}
            errors.append(err)
            log.error("turn %d (%.2f-%.2f s) failed: %s", i, t.start, t.end, e)
            if opts.on_turn_error == "mark":
                segments.append({"speaker": t.speaker, "start": r2(t.start), "end": r2(t.end),
                                 "text": f"[ERROR: this part could not be transcribed: {e}]"})
                heard.append((t, None))
            continue
        if not text:
            empty += 1
            continue
        segments.append({"speaker": t.speaker, "start": r2(t.start), "end": r2(t.end), "text": text})
        heard.append((t, code_of(lang)))

    # A second look at short pieces in a language that carries almost none of
    # the recording. They are heard again in the recording's main language, and
    # dropped when nothing is left. Not done when the caller fixed the language.
    retried = dropped_stray = 0
    seconds: dict[str, float] = defaultdict(float)
    for t, lang in heard:
        if lang:
            seconds[lang] += t.duration
    if seconds and not opts.language:
        spoken = {code_of(x) for x in opts.languages} | {k for k, v in seconds.items() if v >= SPOKEN_SHARE * sum(seconds.values())}
        main = max((k for k in seconds if k in spoken), key=seconds.get, default=None)
        keep = []
        for seg, (t, lang) in zip(segments, heard):
            if main and lang and lang not in spoken and t.duration <= STRAY_MAX_SECONDS:
                try:
                    text, again = await hear(t, main)
                except TranscribeError:
                    keep.append(seg)           # the second hearing failed: the first answer stays
                    continue
                retried += 1
                seconds[lang] -= t.duration
                if not text:
                    dropped_stray += 1
                    continue
                seg = {**seg, "text": text}
                seconds[code_of(again) or main] += t.duration
            keep.append(seg)
        segments = keep
    lang_seconds = {k: v for k, v in seconds.items() if v > 0.005}
    timing["transcribe"] = r2(time.monotonic() - t0)

    if errors and len(errors) == len(turns):
        raise AllTurnsFailed(errors)
    if errors and opts.on_turn_error != "mark":
        raise TurnFailed(errors)

    detected = max(lang_seconds, key=lang_seconds.get) if lang_seconds else None
    language = opts.language or detected
    return {
        "text": "\n".join(s["text"] for s in segments),
        "language": language,
        "segments": segments,
        "model": opts.model,
        "audio_seconds": r2(duration),
        "dropped": {
            # All music-without-speech time that was kept away from the ASR model,
            # whether or not the diarizer had put a speaker turn there.
            "music_seconds": r2(sum(e - s for s, e in music)),
            "music_intervals": [[r2(s), r2(e)] for s, e in music],
            "music_seconds_cut_from_turns": r2(stats.music_seconds_dropped),
            "no_speech_seconds": r2(stats.no_speech_seconds_dropped),
            "no_speech_turns": stats.turns_dropped_no_speech,
            "silence_trimmed_seconds": r2(stats.silence_seconds_trimmed),
        },
        "errors": errors,
        "stats": {
            "speakers": len({s["speaker"] for s in segments}),
            "turns_from_diarizer": stats.turns_in,
            "turns_sent": len(turns),
            "turns_empty": empty,
            "turns_failed": len(errors),
            "prompt_echoes": prompt_echoes,
            "language_retries": retried,
            "language_dropped": dropped_stray,
            "hard_cuts": stats.hard_cuts,
            "speech_seconds": r2(sum(e - s for s, e in speech)),
            "language_seconds": {k: r2(v) for k, v in lang_seconds.items()},
        },
        "timing": timing,
    }
